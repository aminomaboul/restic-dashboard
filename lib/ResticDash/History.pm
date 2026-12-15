package ResticDash::History;
use strict;
use warnings;
use utf8;
use DBI;    # + DBD::SQLite (Alpine : apk add perl-dbi perl-dbd-sqlite)
use File::Basename qw(dirname);
use File::Path qw(make_path);

# Historique SQLite : un enregistrement par snapshot (alimenté à chaque collecte avec tous les
# snapshots du dépôt, donc l'historique existe dès la première collecte et les snapshots
# supprimés par un "forget" y restent). Fournit aussi les séries pour les graphiques.

my @SCHEMA = (
    q{CREATE TABLE IF NOT EXISTS snapshots (
        id          TEXT PRIMARY KEY,
        time        INTEGER NOT NULL,
        hostname    TEXT NOT NULL,
        tags        TEXT NOT NULL,
        files_new   INTEGER,
        files_total INTEGER,
        duration    REAL,
        data_added  INTEGER,
        bytes_total INTEGER
    )},
    q{CREATE INDEX IF NOT EXISTS idx_snapshots_time ON snapshots(time)},
);

sub new {
    my ($class, $config) = @_;
    return bless {
        file => $config->history_db,
    }, $class;
}

sub _connect {
    my ($self, $write) = @_;
    make_path(dirname($self->{file})) if $write;
    my $dbh = DBI->connect("dbi:SQLite:dbname=$self->{file}", '', '', {
        RaiseError     => 1,
        PrintError     => 0,
        AutoCommit     => 1,
        sqlite_unicode => 1,
    }) or die "Connexion SQLite impossible: $DBI::errstr\n";
    $dbh->sqlite_busy_timeout(10_000);
    if ($write) {
        $dbh->do('PRAGMA journal_mode=WAL');    # lecture (serveur) pendant l'écriture (cron)
        $dbh->do($_) for @SCHEMA;
    }
    return $dbh;
}

# Insère les snapshots inconnus. Retourne le nombre de nouvelles lignes.
sub record_snapshots {
    my ($self, $rows) = @_;
    my $dbh = $self->_connect(1);
    my ($before) = $dbh->selectrow_array('SELECT COUNT(*) FROM snapshots');

    $dbh->begin_work;
    my $sth = $dbh->prepare(q{INSERT OR IGNORE INTO snapshots
        (id, time, hostname, tags, files_new, files_total, duration, data_added, bytes_total)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)});
    for my $r (@$rows) {
        next unless defined $r->{id};
        $sth->execute(@{$r}{qw(id time hostname tags files_new files_total duration data_added bytes_total)});
    }
    $dbh->commit;

    my ($after) = $dbh->selectrow_array('SELECT COUNT(*) FROM snapshots');
    $dbh->disconnect;
    return $after - $before;
}

# Séries pour les graphiques (courbes en escalier : chaque valeur est maintenue jusqu'au point suivant).
#
# Pour un hôte ayant plusieurs tags, la valeur à l'instant t est la SOMME, sur ses tags,
# de la valeur du dernier snapshot de chaque tag connu à cet instant. C'est ce qui donne,
# par exemple, la durée "totale" de la dernière sauvegarde de chaque tag d'un même hôte.
sub series {
    my ($self, $until) = @_;
    my $out = {
        until       => ($until // time) + 0,
        repo_size   => [],
        hosts       => [],
        files_new   => {},
        files_total => {},
        duration    => {},
    };
    return $out unless -e $self->{file};

    my $dbh = $self->_connect(0);

    my $snaps = $dbh->selectall_arrayref(
        'SELECT time, hostname, tags, files_new, files_total, duration, bytes_total FROM snapshots ORDER BY time, id');
    $dbh->disconnect;

    # "Somme des derniers snapshots" (tuile « Données sources ») : somme, sur tous les tags, de la
    # taille traitée par le dernier snapshot de chaque tag, à chaque instant.
    my %latest_tag;
    for my $r (@$snaps) {
        next unless defined $r->[6];
        $latest_tag{ $r->[2] } = $r->[6];
        my $sum = 0;
        $sum += $_ for values %latest_tag;
        my $p = $out->{repo_size};
        if (@$p && $p->[-1][0] == $r->[0]) { $p->[-1][1] = $sum + 0; next }
        next if @$p && $p->[-1][1] == $sum;
        push @$p, [$r->[0] + 0, $sum + 0];
    }

    my %hosts;
    for my $m ([files_new => 3], [files_total => 4], [duration => 5]) {
        my ($name, $idx) = @$m;
        my (%latest, %pts);
        for my $r (@$snaps) {
            my $v = $r->[$idx];
            next unless defined $v;
            my ($t, $host, $tag) = @{$r}[0, 1, 2];
            $latest{$host}{$tag} = $v;
            my $sum = 0;
            $sum += $_ for values %{ $latest{$host} };
            $sum = sprintf('%.1f', $sum) + 0;

            my $p = $pts{$host} ||= [];
            if (@$p && $p->[-1][0] == $t) { $p->[-1][1] = $sum; next }
            next if @$p && $p->[-1][1] == $sum;
            push @$p, [$t + 0, $sum];
        }
        $out->{$name} = \%pts;
        $hosts{$_} = 1 for keys %pts;
    }
    $out->{hosts} = [sort keys %hosts];

    # l'axe du temps va au moins jusqu'au dernier point connu
    my $last = 0;
    for my $s ($out->{repo_size}, map { values %{ $out->{$_} } } qw(files_new files_total duration)) {
        $last = $s->[-1][0] if @$s && $s->[-1][0] > $last;
    }
    $out->{until} = $last if $last > $out->{until};
    return $out;
}

1;
