package ResticDash::Store;
use strict;
use warnings;
use utf8;
use JSON::PP;
use File::Basename qw(dirname);
use File::Path qw(make_path);

# Cache JSON partagé entre collect.pl (écriture) et main.pl (lecture).
# L'écriture est atomique (fichier temporaire + rename).

sub new {
    my ($class, $config, %opt) = @_;
    return bless { file => $opt{file} // $config->cache_file, empty => $opt{empty} }, $class;
}

sub write {
    my ($self, $payload) = @_;
    my $file = $self->{file};
    make_path(dirname($file));
    my $tmp = "$file.tmp.$$";
    open my $fh, '>:raw', $tmp or die "Écriture impossible '$tmp': $!\n";
    print {$fh} JSON::PP->new->utf8->canonical->pretty->encode($payload);
    close $fh or die "close '$tmp': $!\n";
    rename $tmp, $file or die "rename '$tmp' -> '$file': $!\n";
    return 1;
}

# Retourne la structure du cache, ou un état "vide" s'il n'existe pas encore.
sub read {
    my ($self) = @_;
    my $file = $self->{file};
    return { %{ $self->{empty} } } if !-e $file && $self->{empty};
    if (!-e $file) {
        return { ok => JSON::PP::false, generated_at => undef, groups => [],
                 error => 'Aucune donnée : collect.pl n\'a pas encore été exécuté.' };
    }
    open my $fh, '<:raw', $file or die "Lecture impossible '$file': $!\n";
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $data = eval { JSON::PP->new->utf8->decode($raw) };
    return { ok => JSON::PP::false, generated_at => undef, groups => [],
             error => "Cache illisible: $@" } if $@;
    return $data;
}

1;
