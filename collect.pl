#!/usr/bin/perl
# collect.pl — appelé par crontab (ou par le bouton « rafraîchir ») : interroge restic
# et écrit le cache JSON lu par main.pl.
#
# Usage :
#   perl collect.pl [-c config.ini]     collecte et met à jour le cache
#   perl collect.pl --print-cron        affiche la ligne de crontab correspondant à config.ini
#
# Codes de sortie : 0 = ok, 1 = erreur restic, 2 = une collecte est déjà en cours
use strict;
use warnings;
use utf8;
use FindBin qw($RealBin);
use lib "$RealBin/lib";
use Getopt::Long;
use JSON::PP;
use Fcntl qw(:flock);
use File::Basename qw(dirname);
use File::Path qw(make_path);
binmode(STDOUT, ':encoding(UTF-8)');
binmode(STDERR, ':encoding(UTF-8)');
use ResticDash::Config;
use ResticDash::Restic;
use ResticDash::Store;

my ($config_path, $print_cron);
GetOptions('c|config=s' => \$config_path, 'print-cron' => \$print_cron)
    or die "Usage: $0 [-c config.ini] [--print-cron]\n";

my $config = ResticDash::Config->load($config_path);

if ($print_cron) {
    my $perl = $^X;
    my $cfg  = defined $config_path ? " -c $config_path" : '';
    printf "%s %s %s/collect.pl%s >> %s/data/collect.log 2>&1\n",
        $config->get('cron', 'expression'), $perl, $RealBin, $cfg, $RealBin;
    exit 0;
}

# Verrou : évite deux collectes simultanées (cron + bouton du dashboard)
my $lock_file = $config->cache_file . '.lock';
make_path(dirname($lock_file));
open my $lock, '>', $lock_file or die "Impossible de créer '$lock_file': $!\n";
unless (flock($lock, LOCK_EX | LOCK_NB)) {
    print "collect: une collecte est déjà en cours\n";
    exit 2;
}

my $store    = ResticDash::Store->new($config);
my $now      = time;
my $previous = $store->read;

my $restic = ResticDash::Restic->new($config);
my ($groups, $total, $rows) = eval { $restic->snapshots_by_tag };
if ($@) {
    my $err = $@;
    chomp $err;
    warn "collect: $err\n";
    # On conserve les dernières données connues pour que le dashboard reste utile.
    $store->write({
        ok              => JSON::PP::false,
        error           => $err,
        generated_at    => $now,
        last_success_at => $previous->{last_success_at} // $previous->{generated_at},
        repo            => $config->get('restic', 'repo'),
        total_snapshots => $previous->{total_snapshots},
        groups          => $previous->{groups} // [],
    });
    exit 1;
}

$store->write({
    ok              => JSON::PP::true,
    error           => undef,
    generated_at    => $now,
    last_success_at => $now,
    repo            => $config->get('restic', 'repo'),
    total_snapshots => $total,
    groups          => $groups,
});
# Historique SQLite pour les graphiques : ne fait jamais échouer la collecte principale.
eval {
    require ResticDash::History;
    my $history = ResticDash::History->new($config);
    $history->record_snapshots($rows);
    1;
} or do { my $e = $@ || 'erreur inconnue'; $e =~ s/\s*\(\@INC.*?\)\s*(?=at )/ /s; chomp $e; warn "collect: historique: $e\n" };

printf "collect: %d snapshot(s) dans %d groupe(s)\n", $total, scalar @$groups;
