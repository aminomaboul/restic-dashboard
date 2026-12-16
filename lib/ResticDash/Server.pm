package ResticDash::Server;
use strict;
use warnings;
use utf8;
use IO::Socket::INET;
use JSON::PP;
use File::Spec;

# Petit serveur HTTP/1.0 basé sur IO::Socket::INET.
#   GET/HEAD  : page statique + /api/snapshots, /api/check, /api/history, /api/config, /healthz
#   POST      : /api/refresh (lance collect.pl puis renvoie le nouveau JSON)
# Un process fils par connexion ; suffisant pour un dashboard perso.

my %MIME = (
    html => 'text/html; charset=utf-8',
    css  => 'text/css; charset=utf-8',
    js   => 'application/javascript; charset=utf-8',
    json => 'application/json; charset=utf-8',
    svg  => 'image/svg+xml',
    png  => 'image/png',
    ico  => 'image/x-icon',
    txt  => 'text/plain; charset=utf-8',
);

sub new {
    my ($class, %args) = @_;
    my $self = bless {
        config => $args{config},
        store  => $args{store},
    }, $class;
    $self->{public} = File::Spec->catdir($args{config}->root, 'public');
    require ResticDash::Store;
    $self->{check_store} = ResticDash::Store->new($args{config}, file => $args{config}->check_file,
        empty => { ok => undef, finished_at => undef });
    return $self;
}

sub run {
    my ($self) = @_;
    my $c    = $self->{config};
    my $host = $c->get('server', 'host');
    my $port = $c->get('server', 'port');

    my $listen = IO::Socket::INET->new(
        LocalAddr => $host, LocalPort => $port,
        Proto => 'tcp', Listen => 20, ReuseAddr => 1,
    ) or die "Impossible d'écouter sur $host:$port : $!\n";

    $SIG{CHLD} = 'IGNORE';    # pas de zombies
    $SIG{PIPE} = 'IGNORE';
    my $stop = 0;
    $SIG{TERM} = $SIG{INT} = sub { $stop = 1; close $listen };

    print STDERR "Dashboard restic disponible sur http://$host:$port/\n";

    while (!$stop) {
        my $client = $listen->accept or next;
        my $pid = fork();
        if (!defined $pid) { close $client; next; }
        if ($pid == 0) {
            close $listen;
            $SIG{TERM} = $SIG{INT} = 'DEFAULT';
            $SIG{CHLD} = 'DEFAULT';    # nécessaire pour que system() (collect.pl) récupère son code retour
            alarm 10;    # protège contre les clients qui ne finissent jamais leur requête
            eval { $self->_handle($client) };
            warn "requête: $@" if $@;
            close $client;
            exit 0;
        }
        close $client;
    }
}

sub _handle {
    my ($self, $client) = @_;

    my $request_line = <$client>;
    return unless defined $request_line;
    $request_line =~ s/\r?\n$//;
    # Consomme les en-têtes
    while (defined(my $h = <$client>)) { last if $h =~ /^\r?\n$/; }
    alarm 30;    # requête reçue : on laisse un peu plus de temps pour répondre

    my ($method, $target) = $request_line =~ m{^(GET|HEAD|POST)\s+(\S+)\s+HTTP/1\.[01]$};
    return $self->_send($client, 405, $MIME{txt}, "Method Not Allowed\n")
        unless $method;

    my ($path) = split /\?/, $target, 2;
    $path =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
    my $head = $method eq 'HEAD';

    if ($method eq 'POST') {
        return $self->_send($client, 405, $MIME{txt}, "Method Not Allowed\n", 0, { Allow => 'GET, HEAD' })
            unless $path eq '/api/refresh';
        return $self->_refresh($client);
    }

    if ($path eq '/api/snapshots') {
        my $data = $self->{store}->read;
        return $self->_send($client, 200, $MIME{json}, _json($data), $head, { 'Cache-Control' => 'no-store' });
    }
    if ($path eq '/api/config') {
        my $c = $self->{config};
        my $conf = {
            title                => $c->get('dashboard', 'title'),
            warn_after_hours     => $c->get('dashboard', 'warn_after_hours') + 0,
            critical_after_hours => $c->get('dashboard', 'critical_after_hours') + 0,
            refresh_seconds      => $c->get('dashboard', 'refresh_seconds') + 0,
            check_enabled        => $c->check_enabled ? JSON::PP::true : JSON::PP::false,
        };
        return $self->_send($client, 200, $MIME{json}, _json($conf), $head, { 'Cache-Control' => 'no-store' });
    }
    if ($path eq '/api/check') {
        return $self->_send($client, 200, $MIME{json}, _json($self->{check_store}->read), $head, { 'Cache-Control' => 'no-store' });
    }
    if ($path eq '/api/history') {
        return $self->_send($client, 200, $MIME{json}, _json($self->_history), $head, { 'Cache-Control' => 'no-store' });
    }
    if ($path eq '/healthz') {
        return $self->_send($client, 200, $MIME{txt}, "ok\n", $head);
    }

    $path = '/index.html' if $path eq '/';
    return $self->_static($client, $path, $head);
}

# Lance collect.pl (même script que le cron), attend la fin, puis renvoie le cache à jour.
sub _refresh {
    my ($self, $client) = @_;
    my $c = $self->{config};

    my $timeout = $c->get('restic', 'timeout') || 0;
    alarm($timeout ? $timeout + 30 : 0);

    my $script = File::Spec->catfile($c->root, 'collect.pl');
    system($^X, $script, '-c', $c->config_path);
    # code 0 = ok, 1 = erreur restic (consignée dans le cache), 2 = collecte déjà en cours :
    # dans tous les cas on renvoie l'état courant du cache.

    return $self->_send($client, 200, $MIME{json}, _json($self->{store}->read), 0,
        { 'Cache-Control' => 'no-store' });
}

# Séries des graphiques. Chargé à la demande : sans DBI/DBD::SQLite, le reste du dashboard fonctionne.
sub _history {
    my ($self) = @_;
    my $cache = $self->{store}->read;
    my $until = $cache->{last_success_at} // $cache->{generated_at} // time;
    my $data = eval {
        require ResticDash::History;
        ResticDash::History->new($self->{config})->series($until);
    };
    return $data if $data;
    my $err = $@ || 'historique indisponible';
    if ($err =~ /^Can't locate (\S+)\.pm/) { (my $m = $1) =~ s{/}{::}g; $err = "module Perl manquant : $m (installer DBI et DBD::SQLite)" }
    $err =~ s/\s+at \S+ line \d+.*//s;
    return { error => $err };
}

sub _static {
    my ($self, $client, $path, $head) = @_;

    # Anti path-traversal : segments simples uniquement
    my @parts = grep { length } split m{/}, $path;
    if (!@parts || grep { $_ eq '..' || $_ =~ /^\./ || $_ =~ /[\\\0]/ } @parts) {
        return $self->_send($client, 404, $MIME{txt}, "Not Found\n", $head);
    }
    my $file = File::Spec->catfile($self->{public}, @parts);
    return $self->_send($client, 404, $MIME{txt}, "Not Found\n", $head)
        unless -f $file;

    my ($ext) = $file =~ /\.([A-Za-z0-9]+)$/;
    my $type = $MIME{lc($ext // '')} // 'application/octet-stream';

    open my $fh, '<:raw', $file or return $self->_send($client, 403, $MIME{txt}, "Forbidden\n", $head);
    local $/;
    my $body = <$fh>;
    close $fh;
    return $self->_send($client, 200, $type, $body, $head);
}

sub _json { JSON::PP->new->utf8->canonical->encode($_[0]) }

sub _send {
    my ($self, $client, $code, $type, $body, $head, $extra) = @_;
    my %reason = (200 => 'OK', 403 => 'Forbidden', 404 => 'Not Found', 405 => 'Method Not Allowed');
    my $hdr = "HTTP/1.0 $code $reason{$code}\r\n"
            . "Content-Type: $type\r\n"
            . 'Content-Length: ' . length($body) . "\r\n"
            . "Connection: close\r\n"
            . "X-Content-Type-Options: nosniff\r\n";
    $hdr .= "$_: $extra->{$_}\r\n" for sort keys %{ $extra || {} };
    $hdr .= "\r\n";
    binmode $client;
    print {$client} $hdr;
    print {$client} $body unless $head;
}

1;
