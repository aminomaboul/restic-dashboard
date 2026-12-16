package ResticDash::Restic;
use strict;
use warnings;
use utf8;
use JSON::PP;
use IO::Select;
use Encode qw(decode);
use Time::Local qw(timegm);

# Exécute restic (sans passer par un shell) et décode son JSON.

sub new {
    my ($class, $config) = @_;
    return bless { config => $config }, $class;
}

# Retourne (\@groupes, $nb_total_snapshots, \@lignes_historique).
#  - chaque groupe ne garde que son dernier snapshot, plus 'snapshot_count'
#  - @lignes_historique contient une ligne aplatie par snapshot (pour la base SQLite)
sub snapshots_by_tag {
    my ($self) = @_;
    my $data = $self->_run_json('snapshots', '--group-by', 'tags', '--json');
    die "Sortie JSON de restic invalide: tableau attendu\n" unless ref $data eq 'ARRAY';

    my ($total, @groups, @rows) = (0);
    for my $g (@$data) {
        my $snaps = $g->{snapshots} || [];
        next unless @$snaps;
        $total += @$snaps;
        my ($latest) = sort { _epoch($b->{time}) <=> _epoch($a->{time}) } @$snaps;
        push @groups, {
            group_key      => $g->{group_key},
            snapshot_count => scalar @$snaps,
            snapshots      => [$latest],
        };
        push @rows, map { _row($_) } @$snaps;
    }
    return (\@groups, $total, \@rows);
}

sub _row {
    my ($s) = @_;
    my $sum   = $s->{summary} || {};
    my $start = _epoch($sum->{backup_start});
    my $end   = _epoch($sum->{backup_end});
    return {
        id          => $s->{id},
        time        => int(_epoch($s->{time})),
        hostname    => $s->{hostname} // '',
        tags        => join(',', @{ $s->{tags} || [] }),
        files_new   => $sum->{files_new},
        files_total => $sum->{total_files_processed},
        duration    => ($start && $end && $end >= $start) ? $end - $start : undef,
        data_added  => $sum->{data_added},
        bytes_total => $sum->{total_bytes_processed},
    };
}

sub _run_json {
    my ($self, @args) = @_;
    my $stdout = $self->_run(@args);
    my $data = eval { JSON::PP->new->utf8->decode($stdout) };
    die "Sortie JSON de restic invalide: $@" if $@;
    return $data;
}

# Version qui ne lève pas d'erreur si restic échoue : retourne ($status, $stdout, $stderr, $timed_out, $timeout).
# Options : timeout (secondes, 0 = illimité), prefix (commande préfixe, ex. nice).
sub _exec {
    my ($self, $opt, @args) = @_;
    my $c = $self->{config};

    my $repo = $c->get('restic', 'repo')
        or die "restic.repo n'est pas défini dans la configuration\n";

    my @cmd = (@{ $opt->{prefix} || [] }, $c->get('restic', 'bin'), '-r', $repo, @args, '--no-lock');

    local $ENV{RESTIC_PASSWORD} = $c->get('restic', 'password')
        if length($c->get('restic', 'password') // '');
    local $ENV{RESTIC_PASSWORD_FILE} = $c->get('restic', 'password_file')
        if length($c->get('restic', 'password_file') // '');

    my $timeout = exists $opt->{timeout} ? ($opt->{timeout} || 0) : ($c->get('restic', 'timeout') || 0);

    pipe(my $out_r, my $out_w) or die "pipe: $!\n";
    pipe(my $err_r, my $err_w) or die "pipe: $!\n";

    my $pid = fork();
    die "fork: $!\n" unless defined $pid;
    if ($pid == 0) {
        close $out_r; close $err_r;
        open STDOUT, '>&', $out_w or exit 127;
        open STDERR, '>&', $err_w or exit 127;
        open STDIN,  '<', '/dev/null';
        exec { $cmd[0] } @cmd or do { print STDERR "exec '$cmd[0]': $!\n"; exit 127 };
    }
    close $out_w; close $err_w;

    my ($stdout, $stderr) = ('', '');
    my $sel = IO::Select->new($out_r, $err_r);
    my $deadline = $timeout ? time + $timeout : 0;
    my $timed_out = 0;

    while ($sel->count) {
        my $wait = $deadline ? $deadline - time : undef;
        if (defined $wait && $wait <= 0) { $timed_out = 1; kill 'KILL', $pid; last; }
        for my $fh ($sel->can_read(defined $wait ? $wait : undef)) {
            my $n = sysread($fh, my $buf, 65536);
            if (!$n) { $sel->remove($fh); next; }
            if ($fh == $out_r) { $stdout .= $buf } else { $stderr .= $buf }
        }
    }
    waitpid($pid, 0);
    my $status = $?;
    $stderr = decode('UTF-8', $stderr);

    return ($status, $stdout, $stderr, $timed_out, $timeout);
}

sub _run {
    my ($self, @args) = @_;
    my ($status, $stdout, $stderr, $timed_out, $timeout) = $self->_exec({}, @args);
    die "restic: délai dépassé (${timeout}s)\n" if $timed_out;
    if ($status != 0) {
        $stderr =~ s/\s+$//;
        my $code = $status >> 8;
        die "restic a échoué (code $code): " . ($stderr || 'aucune sortie') . "\n";
    }
    return $stdout;
}

# restic check. Options : subset ('' = structure seule, sinon "2%" ou "1/10"), timeout, low_priority.
# Retourne { ok, exit_code, message } (message = fin de la sortie de restic).
sub check {
    my ($self, %o) = @_;
    my @args = ('check');
    push @args, "--read-data-subset=$o{subset}" if length($o{subset} // '');

    my @prefix;
    if ($o{low_priority}) {
        # on n'utilise nice / ionice que s'ils fonctionnent dans cet environnement (ex. conteneur)
        for my $p (['nice', '-n', '19'], ['ionice', '-c3']) {
            push @prefix, @$p if system(join(' ', @$p) . ' true >/dev/null 2>&1') == 0;
        }
    }

    my ($status, $stdout, $stderr, $timed_out, $timeout) =
        $self->_exec({ timeout => $o{timeout}, prefix => \@prefix }, @args);
    my $code = $status >> 8;

    my $text = join "\n", grep { length } map { s/\s+$//r } ($stdout, $stderr);
    my @lines = split /\n/, $text;
    @lines = @lines[-10 .. -1] if @lines > 10;
    my $message = join "\n", @lines;
    $message = "délai dépassé (${timeout}s)" if $timed_out;
    $message = substr($message, -800) if length $message > 800;

    return { ok => ($status == 0 && !$timed_out) ? 1 : 0, exit_code => $code, message => $message };
}

# "2026-11-17T01:15:01.609228934+01:00" -> epoch (les fuseaux peuvent différer entre snapshots)
sub _epoch {
    my ($t) = @_;
    return 0 unless defined $t
        && $t =~ /^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d+))?(Z|[+-]\d\d:\d\d)$/;
    my ($y, $mo, $d, $h, $mi, $s, $frac, $tz) = ($1, $2, $3, $4, $5, $6, $7, $8);
    my $e = timegm($s, $mi, $h, $d, $mo - 1, $y);
    if ($tz ne 'Z') {
        my ($sign, $th, $tm) = $tz =~ /([+-])(\d\d):(\d\d)/;
        my $off = $th * 3600 + $tm * 60;
        $e -= $sign eq '+' ? $off : -$off;
    }
    return $e + (defined $frac ? "0.$frac" : 0);
}

1;
