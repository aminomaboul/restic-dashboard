# Dashboard restic - image Alpine
# 'alpine:3' suit la dernière Alpine 3.x ; 'restic' doit être >= 0.17 (champ "summary" des snapshots)
FROM alpine:3

ENV TZ=Africa/Algiers

# perl + DBI/SQLite pour l'historique, restic pour les données, tzdata pour TZ,
# tini comme PID 1 (gestion propre des signaux et des processus zombies)
RUN apk add --no-cache perl perl-dbi perl-dbd-sqlite restic tzdata tini

WORKDIR /app
COPY main.pl collect.pl check.pl config.ini entrypoint.sh ./
COPY lib ./lib
COPY public ./public
RUN chmod +x /app/entrypoint.sh && mkdir -p /app/data

# cache JSON, base SQLite et verrou
VOLUME /app/data
EXPOSE 8080

HEALTHCHECK --interval=60s --timeout=5s --start-period=10s \
  CMD wget -q -O /dev/null "http://127.0.0.1:${DASH_PORT:-8080}/healthz" || exit 1

ENTRYPOINT ["/sbin/tini", "--", "/app/entrypoint.sh"]
