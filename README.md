# Restic Dashboard

Un petit tableau de bord web, minimaliste, pour surveiller un dépôt [restic](https://restic.net/) : état du dernier snapshot de chaque tag, historique des sauvegardes en graphiques et vérification d'intégrité optionnelle.

Écrit en Perl, sans framework : un serveur HTTP léger, un script appelé par cron et une page HTML/CSS/JS sans dépendance externe.

![Restic Dashboard](docs/screenshot.png)

## Fonctionnalités

- **Dernier snapshot par tag** : hôte, ancienneté, durée, nombre de fichiers, données ajoutées, taille. Un clic sur une ligne affiche le détail (chemins, blobs, version de restic…).
- **Statuts selon l'ancienneté** : `OK` (moins de 48 h), `Ancien` (orange) et `Critique` (plus de 7 jours). Les seuils sont réglables.
- **Tuiles de résumé** : nombre de snapshots, intégrité du dépôt, tags OK, tags critiques, dernier backup, taille des données sources.
- **Quatre graphiques d'historique** (courbes en escalier) : taille totale, nouveaux fichiers par hôte, total de fichiers par hôte, durée de sauvegarde par hôte. Survol avec infobulle, légende cliquable pour masquer un hôte (l'échelle se recalcule) et sélecteur de période (7 j, 30 j, 90 j, tout).
- **Bouton ↻** : lance une collecte immédiate puis rafraîchit la page.
- **Historique SQLite** reconstitué dès la première collecte à partir de tous les snapshots du dépôt.
- **`restic check` périodique** (désactivé par défaut) : structure seule ou relecture d'une partie des données, à basse priorité.
- Thème clair ou sombre automatique, image Docker Alpine prête à l'emploi.

## Fonctionnement

```
cron ──► collect.pl ──► restic snapshots --group-by tags --json --no-lock
                │
                ├──► data/snapshots.json   (dernier snapshot de chaque tag)
                └──► data/history.sqlite   (un enregistrement par snapshot)

cron ──► check.pl ──► restic check [--read-data-subset=…] --no-lock
                └──► data/check.json       (résultat du dernier check)

main.pl ──► sert public/ (HTML, CSS, JS) et l'API JSON qui lit ces fichiers
```

Le serveur web ne lance restic que lorsqu'on clique sur le bouton ↻ (il exécute alors `collect.pl`). Toutes les commandes restic utilisent `--no-lock` : le dépôt peut donc être monté en **lecture seule**.

## Prérequis

- Perl 5 (modules du cœur uniquement pour le serveur et la collecte)
- [restic](https://restic.net/) **0.17 ou plus** (le champ `summary` des snapshots est nécessaire)
- `DBI` et `DBD::SQLite` pour l'historique et les graphiques (facultatif : sans eux, le tableau et les tuiles fonctionnent, les graphiques affichent un message)
  - Debian / Ubuntu : `apt install libdbi-perl libdbd-sqlite3-perl`
  - Alpine : `apk add perl-dbi perl-dbd-sqlite`

## Installation sans Docker

```bash
git clone <url-du-depot> restic-dashboard
cd restic-dashboard

# 1. Renseigner le dépôt restic et son mot de passe
nano config.ini
chmod 600 config.ini

# 2. Première collecte, puis démarrage du serveur
perl collect.pl
perl main.pl            # http://localhost:8080

# 3. Planifier la collecte : afficher la ligne de crontab, puis la coller dans `crontab -e`
perl collect.pl --print-cron
```

Pour la vérification d'intégrité (facultative) : passer `enabled = true` dans la section `[check]`, puis `perl check.pl --print-cron` pour obtenir la ligne cron correspondante.

Options : `perl main.pl -c autre.ini -p 9000` (fichier de configuration et port).

## Installation avec Docker

Construire l'image :

```bash
docker build -t restic-dashboard .
```

Lancer le conteneur :

```bash
docker run -d --name restic-dashboard --restart unless-stopped \
  -p 8080:8080 \
  -e TZ=Europe/Paris \
  -v /mnt/ironwolf/restic:/mnt/ironwolf/restic:ro \
  -v "$(pwd)/config.ini:/app/config.ini:ro" \
  -v restic-dashboard-data:/app/data \
  restic-dashboard
```

Ou avec Docker Compose / Portainer :

```yaml
services:
  restic-dashboard:
    container_name: restic-dashboard
    image: restic-dashboard
    environment:
      TZ: 'Europe/Paris'
    volumes:
      - /mnt/ironwolf/restic:/mnt/ironwolf/restic:ro
      - /etc/restic-dashboard/config.ini:/app/config.ini:ro
      - restic-dashboard-data:/app/data
    ports:
      - "8080:8080"
    restart: unless-stopped

volumes:
  restic-dashboard-data:
```

Au démarrage, `entrypoint.sh` génère la crontab à partir de `config.ini` (collecte, et vérification d'intégrité si elle est activée), lance `crond`, déclenche une première collecte, puis démarre le serveur. Les journaux sont accessibles avec `docker logs`.

Remarques :

- Le dépôt doit être monté au **même chemin** que `repo` dans `config.ini`, ou être indiqué avec `-e RESTIC_REPOSITORY=…`.
- Le volume `/app/data` conserve le cache, l'historique SQLite et le résultat du dernier check.
- `config.ini` doit exister sur l'hôte avant le démarrage, sinon Docker crée un dossier à sa place.
- Après une modification de la configuration, redémarrer le conteneur.

## Configuration

Tout se règle dans `config.ini` (un chemin relatif est relatif au dossier du projet).

| Section | Clé | Défaut | Rôle |
|---|---|---|---|
| `[restic]` | `bin` | `restic` | Binaire restic |
| | `repo` | | Dépôt restic |
| | `password` / `password_file` | | Mot de passe, ou fichier qui le contient |
| | `timeout` | `300` | Durée maximale d'une commande restic, en secondes |
| `[server]` | `host` / `port` | `0.0.0.0` / `8080` | Adresse et port d'écoute |
| `[cron]` | `expression` | `*/30 * * * *` | Fréquence de la collecte |
| `[data]` | `cache_file` | `data/snapshots.json` | Cache JSON de la dernière collecte |
| `[history]` | `db_file` | `data/history.sqlite` | Base SQLite de l'historique |
| `[check]` | `enabled` | `false` | Active `restic check` |
| | `expression` | `0 4 * * 0` | Fréquence (ici le dimanche à 4 h) |
| | `read_data_subset` | *(vide)* | Vide : structure seule. `5%` : relit en plus une partie des données |
| | `timeout` | `7200` | Durée maximale du check, en secondes |
| | `low_priority` | `true` | Utilise `nice` et `ionice` quand c'est possible |
| `[dashboard]` | `title` | `Restic Dashboard` | Titre de la page |
| | `warn_after_hours` | `48` | Au-delà : statut « Ancien » |
| | `critical_after_hours` | `168` | Au-delà : statut « Critique » |
| | `refresh_seconds` | `60` | Rafraîchissement automatique de la page (0 : désactivé) |

Variables d'environnement (prioritaires sur le fichier) : `RESTIC_REPOSITORY`, `RESTIC_PASSWORD`, `RESTIC_PASSWORD_FILE`, `DASH_PORT`, `RESTIC_DASH_CONFIG` (chemin du fichier de configuration). Avec Docker, `CRON_EXPRESSION` remplace l'expression cron de la collecte.

### Choisir `read_data_subset`

`restic check` sans option ne vérifie que la structure du dépôt, ce qui est léger. Avec `read_data_subset = 5%`, chaque passage relit en plus environ 5 % des données, tirées au hasard : c'est plus lourd en disque et en CPU, et le temps dépend de la taille du dépôt. Commencer par un petit pourcentage, relever la durée dans `data/check.json` (champ `duration`), puis ajuster, en pensant à augmenter `timeout` si besoin.

## API

| Route | Rôle |
|---|---|
| `GET /api/snapshots` | Dernier snapshot de chaque tag |
| `GET /api/history` | Séries des graphiques |
| `GET /api/check` | Résultat du dernier `restic check` |
| `GET /api/config` | Réglages utiles à la page |
| `POST /api/refresh` | Lance `collect.pl` puis renvoie le résultat |
| `GET /healthz` | Contrôle de santé |

## Sécurité

- Le serveur est volontairement simple et **sans authentification** : ne pas l'exposer directement sur Internet. Pour un accès distant, le placer derrière un reverse proxy avec authentification.
- N'importe quel visiteur peut déclencher une collecte avec le bouton ↻.
- Le mot de passe du dépôt est en clair dans `config.ini` : restreindre les droits du fichier (`chmod 600`) ou utiliser `password_file`.

## Structure du projet

```
main.pl                  serveur HTTP
collect.pl               collecte (appelé par cron ou par le bouton ↻)
check.pl                 vérification d'intégrité (appelé par cron)
config.ini               configuration
lib/ResticDash/
  Config.pm              lecture de la configuration
  Restic.pm              exécution de restic et analyse du JSON
  Store.pm               fichiers JSON (cache, résultat du check)
  History.pm             historique SQLite et séries des graphiques
  Server.pm              serveur HTTP et API
public/                  index.html, style.css, app.js, charts.js, favicon.svg
Dockerfile, entrypoint.sh
```

## Remerciements

Le style de la page s'inspire de [restic-explorer](https://github.com/tmseidel/restic-explorer).
