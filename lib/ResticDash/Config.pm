package ResticDash::Config;
use strict;
use warnings;
use utf8;
use File::Spec;
use File::Basename qw(dirname);
use Cwd qw(abs_path);

# Parseur INI minimal (modules du coeur Perl uniquement, pour rester léger sous Alpine).

my %DEFAULTS = (
    restic => {
        bin      => 'restic',
        repo     => '',
        password => '',
        password_file => '',
        timeout  => 300,
    },
    server => { host => '0.0.0.0', port => 8080 },
    cron   => { expression => '*/30 * * * *' },
    data   => { cache_file => 'data/snapshots.json' },
    history => { db_file => 'data/history.sqlite' },
    check  => {
        enabled => 0, expression => '0 4 * * 0', read_data_subset => '',
        timeout => 7200, low_priority => 1, file => 'data/check.json',
    },
    dashboard => {
        title                => 'Restic Dashboard',
        warn_after_hours     => 48,
        critical_after_hours => 168,
        refresh_seconds      => 60,
    },
);

# Dossier racine du projet (parent de lib/)
sub root_dir {
    my $here = abs_path(dirname(__FILE__));    # .../lib/ResticDash
    return abs_path(File::Spec->catdir($here, '..', '..'));
}

sub load {
    my ($class, $path) = @_;
    $path //= $ENV{RESTIC_DASH_CONFIG} // File::Spec->catfile(root_dir(), 'config.ini');

    my %cfg = map { $_ => { %{ $DEFAULTS{$_} } } } keys %DEFAULTS;

    open my $fh, '<:encoding(UTF-8)', $path
        or die "Impossible de lire la configuration '$path': $!\n";
    my $section = '';
    while (my $line = <$fh>) {
        chomp $line;
        $line =~ s/\r$//;
        next if $line =~ /^\s*(?:[;#].*)?$/;
        if ($line =~ /^\s*\[([^\]]+)\]\s*$/) {
            $section = lc $1;
            next;
        }
        if ($line =~ /^\s*([^=\s]+)\s*=\s*(.*?)\s*$/) {
            my ($k, $v) = (lc $1, $2);
            $v =~ s/^"(.*)"$/$1/;
            $cfg{$section}{$k} = $v;
            next;
        }
        warn "config: ligne ignorée ($path:$.): $line\n";
    }
    close $fh;

    # Variables d'environnement prioritaires (pratique pour Docker)
    $cfg{restic}{repo}     = $ENV{RESTIC_REPOSITORY} if defined $ENV{RESTIC_REPOSITORY};
    $cfg{restic}{password} = $ENV{RESTIC_PASSWORD}   if defined $ENV{RESTIC_PASSWORD};
    $cfg{server}{port}     = $ENV{DASH_PORT}         if defined $ENV{DASH_PORT};

    my $self = bless { cfg => \%cfg, path => $path }, $class;
    $self->{root} = root_dir();
    return $self;
}

sub get {
    my ($self, $section, $key) = @_;
    return $self->{cfg}{$section}{$key};
}

sub root { $_[0]{root} }

# Chemin du fichier de configuration effectivement chargé
sub config_path { $_[0]{path} }

# Résout un chemin relatif par rapport à la racine du projet
sub resolve_path {
    my ($self, $p) = @_;
    return $p if File::Spec->file_name_is_absolute($p);
    return File::Spec->catfile($self->{root}, $p);
}

sub cache_file { $_[0]->resolve_path($_[0]->get('data', 'cache_file')) }
sub check_file { $_[0]->resolve_path($_[0]->get('check', 'file')) }

# Booléen d'un fichier INI : 1 / true / yes / on
sub flag {
    my ($self, $section, $key) = @_;
    return (($self->get($section, $key) // '') =~ /^(?:1|true|yes|on)$/i) ? 1 : 0;
}
sub check_enabled { $_[0]->flag('check', 'enabled') }
sub history_db { $_[0]->resolve_path($_[0]->get('history', 'db_file')) }

1;
