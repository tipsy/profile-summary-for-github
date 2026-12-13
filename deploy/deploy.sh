#!/usr/bin/env bash
# Deploys the committed code (HEAD) to the server it shares with Argus: the compose project in /opt/$APP, and the site in
# /opt/sites/$APP.caddy for Argus's Caddy, which does HTTPS. The server keeps deploy/.env and the Docker volumes;
# the previous copy of the code is kept as /opt/$APP.prev.
#   ./deploy/deploy.sh                 (default server: root@5.222.67.12)
#   SERVER=root@host ./deploy/deploy.sh
set -euo pipefail
APP=profile-summary
SERVER="${SERVER:-root@5.222.67.12}"
cd "$(git rev-parse --show-toplevel)"

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "Uncommitted changes: commit first (deploy sends HEAD, not the working tree)." >&2
  exit 1
fi
echo "Deploying $(git log -1 --format='%h %s') to $SERVER"

remote='
  set -eo pipefail
  test -f /opt/@APP@/deploy/.env || { echo "Missing /opt/@APP@/deploy/.env: fill it in from deploy/.env.example" >&2; exit 1; }
  docker network inspect web >/dev/null 2>&1 || docker network create web >/dev/null
  rm -rf /opt/@APP@-new && mkdir /opt/@APP@-new && tar -x -C /opt/@APP@-new
  cp /opt/@APP@/deploy/.env /opt/@APP@-new/deploy/.env && chmod 600 /opt/@APP@-new/deploy/.env
  rm -rf /opt/@APP@.prev && mv /opt/@APP@ /opt/@APP@.prev && mv /opt/@APP@-new /opt/@APP@
  cd /opt/@APP@/deploy && docker compose up -d --build --remove-orphans 2>&1 | tail -2

  # The site goes to Caddy. If Caddy refuses it, the old one is put back, so a later Caddy restart cannot fail on it.
  mkdir -p /opt/sites && site=/opt/sites/@APP@.caddy
  if ! cmp -s site.caddy "$site"; then
    [ -f "$site" ] && cp "$site" "$site.old"
    cp site.caddy "$site"
    caddy=$(docker ps -q -f label=com.docker.compose.service=caddy | head -1)
    if docker exec "$caddy" caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1; then
      echo "Caddy: site updated"
    else
      if [ -f "$site.old" ]; then mv "$site.old" "$site"; else rm -f "$site"; fi
      docker exec "$caddy" caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1 || true
      echo "Caddy refused site.caddy, kept the old one" >&2; exit 1
    fi
    rm -f "$site.old"
  fi

  docker image prune -f >/dev/null
  sleep 5 && docker compose ps --format "{{.Service}}: {{.Status}}"
  docker compose logs --since 1m @APP@ 2>&1 | grep -iE "error|exception" | head -5 || true
'
git archive --format=tar HEAD | ssh -o BatchMode=yes "$SERVER" "${remote//@APP@/$APP}"
