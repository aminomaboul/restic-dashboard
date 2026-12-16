#!/usr/bin/perl
# check.pl — vérification d'intégrité du dépôt (restic check). À lancer rarement (cron hebdomadaire),
# avec sa propre ligne de crontab : voir la section [check] de config.ini.
#
# Usage :
#   perl check.pl [-c config.ini]     lance la vérification et enregistre le résultat (data/check.json)
#   perl check.pl --print-cron        affiche la ligne de crontab correspondante
#
# Codes de sortie : 0 = ok (ou désactivé), 1 = erreur détectée / échec, 2 = un check est déjà en cours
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
    my $cfg = defined $config_path ? " -c $config_path" : '';
    printf "%s %s %s/check.pl%s >> %s/data/check.log 2>&1\n",
        $config->get('check', 'expression'), $^X, $RealBin, $cfg, $RealBin;
    exit 0;
}

unless ($config->check_enabled) {
    print "check: désactivé (voir la section [check] de config.ini)\n";
    exit 0;
}

my $subset = $config->get('check', 'read_data_subset') // '';
die "check: read_data_subset invalide '$subset' (exemples : 2%  ou  1/10)\n"
    if length $subset && $subset !~ m{^(?:\d+(?:\.\d+)?%|\d+/\d+|\d+[KMGT]?)$}i;

# Verrou : jamais deux vérifications en même temps
my $file = $config->check_file;
make_path(dirname($file));
open my $lock, '>', "$file.lock" or die "Impossible de créer le verrou: $!\n";
unless (flock($lock, LOCK_EX | LOCK_NB)) {
    print "check: une vérification est déjà en cours\n";
    exit 2;
}

my $store   = ResticDash::Store->new($config, file => $file);
my $started = time;
print "check: démarrage (" . (length $subset ? "structure + données $subset" : 'structure seule') . ")\n";

my $r = eval {
    ResticDash::Restic->new($config)->check(
        subset       => $subset,
        timeout      => $config->get('check', 'timeout'),
        low_priority => $config->flag('check', 'low_priority'),
    );
};
if ($@) {
    my $e = $@;
    chomp $e;
    $r = { ok => 0, exit_code => undef, message => $e };
}

my $end = time;
$store->write({
    ok               => $r->{ok} ? JSON::PP::true : JSON::PP::false,
    started_at       => $started,
    finished_at      => $end,
    duration         => $end - $started,
    read_data_subset => $subset,
    exit_code        => $r->{exit_code},
    message          => $r->{message},
});

printf "check: %s en %d s\n", $r->{ok} ? 'OK' : "ERREUR - $r->{message}", $end - $started;
exit($r->{ok} ? 0 : 1);
