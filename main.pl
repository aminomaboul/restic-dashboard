#!/usr/bin/perl
# main.pl — serveur HTTP du dashboard restic.
# Sert la page web (public/) et l'API JSON /api/snapshots alimentée par collect.pl.
#
# Usage : perl main.pl [-c config.ini] [-p PORT]
use strict;
use warnings;
use utf8;
use FindBin qw($RealBin);
use lib "$RealBin/lib";
use Getopt::Long;
binmode(STDOUT, ':encoding(UTF-8)');
binmode(STDERR, ':encoding(UTF-8)');
use ResticDash::Config;
use ResticDash::Store;
use ResticDash::Server;

my ($config_path, $port);
GetOptions('c|config=s' => \$config_path, 'p|port=i' => \$port)
    or die "Usage: $0 [-c config.ini] [-p PORT]\n";

my $config = ResticDash::Config->load($config_path);
$config->{cfg}{server}{port} = $port if $port;

ResticDash::Server->new(
    config => $config,
    store  => ResticDash::Store->new($config),
)->run;
