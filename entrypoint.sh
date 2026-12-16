#!/bin/sh
# Point d'entrée du conteneur :
#   1. génère la crontab à partir de [cron] expression (config.ini) ou de $CRON_EXPRESSION
#   2. lance crond (qui exécute collect.pl) et une première collecte
#   3. démarre le serveur web (main.pl)
set -eu

APP_DIR="${APP_DIR:-/app}"
CRONTAB_FILE="${CRONTAB_FILE:-/etc/crontabs/root}"
ENV_FILE="${ENV_FILE:-/etc/dash.env}"
cd "$APP_DIR"

# --- 1. variables d'environnement à transmettre aux tâches cron (crond ne les hérite pas)
: > "$ENV_FILE"
chmod 600 "$ENV_FILE"
for name in TZ RESTIC_DASH_CONFIG RESTIC_REPOSITORY RESTIC_PASSWORD RESTIC_PASSWORD_FILE DASH_PORT; do
  eval "isset=\${$name+x}"
  if [ -n "$isset" ]; then
    eval "value=\${$name}"
    escaped=$(printf '%s' "$value" | sed "s/'/'\\\\''/g")
    printf "export %s='%s'\n" "$name" "$escaped" >> "$ENV_FILE"
  fi
done

# --- 2. crontab
if [ -n "${CRON_EXPRESSION:-}" ]; then
  EXPR="$CRON_EXPRESSION"
else
  EXPR=$(perl -I"$APP_DIR/lib" -MResticDash::Config \
    -e 'my $c = ResticDash::Config->load; print $c->get("cron", "expression")')
fi
if [ "$(printf '%s' "$EXPR" | wc -w)" -ne 5 ]; then
  echo "entrypoint: expression cron invalide : '$EXPR' (5 champs attendus)" >&2
  exit 1
fi

mkdir -p "$(dirname "$CRONTAB_FILE")" "$APP_DIR/data"
echo "$EXPR . $ENV_FILE; cd $APP_DIR && $(command -v perl) $APP_DIR/collect.pl >> /proc/1/fd/1 2>&1" > "$CRONTAB_FILE"
echo "entrypoint: collecte planifiée '$EXPR' (TZ=${TZ:-UTC})"

# vérification d'intégrité (restic check) : seulement si [check] enabled = true dans config.ini
CHECK_EXPR=$(perl -I"$APP_DIR/lib" -MResticDash::Config \
  -e 'my $c = ResticDash::Config->load; print $c->check_enabled ? $c->get("check", "expression") : ""')
if [ -n "$CHECK_EXPR" ]; then
  if [ "$(printf '%s' "$CHECK_EXPR" | wc -w)" -ne 5 ]; then
    echo "entrypoint: expression cron [check] invalide : '$CHECK_EXPR' (5 champs attendus)" >&2
    exit 1
  fi
  echo "$CHECK_EXPR . $ENV_FILE; cd $APP_DIR && $(command -v perl) $APP_DIR/check.pl >> /proc/1/fd/1 2>&1" >> "$CRONTAB_FILE"
  echo "entrypoint: vérification d'intégrité planifiée '$CHECK_EXPR'"
fi

crond -b -l 8 -L /dev/stdout

# première collecte en arrière-plan : la page a des données sans attendre le cron
# (le verrou de collect.pl évite tout chevauchement avec le cron)
( perl "$APP_DIR/collect.pl" 2>&1 & )

# --- 3. serveur web (devient le processus principal)
exec perl "$APP_DIR/main.pl"
