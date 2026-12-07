#!/bin/sh
set -e
mkdir -p /home/node/app/data
cd /home/node/app
CFG=/home/node/app/data/config.yaml
[ -s "$CFG" ] || cp /opt/st-bootstrap.yaml "$CFG"
if [ -n "$BACKUP_URL" ] && [ ! -d /home/node/app/data/default-user ]; then
  echo "RESTORE: downloading $BACKUP_URL"
  if [ -n "$BACKUP_TOKEN" ]; then
    wget -q --header "Authorization: Bearer $BACKUP_TOKEN" -O /tmp/backup.tgz "$BACKUP_URL" && \
      tar -xzf /tmp/backup.tgz -C /home/node/app/data && echo "RESTORE OK" || echo "RESTORE FAILED"
  else
    wget -qO /tmp/backup.tgz "$BACKUP_URL" && \
      tar -xzf /tmp/backup.tgz -C /home/node/app/data && echo "RESTORE OK" || echo "RESTORE FAILED"
  fi
fi
exec node server.js --listen --configPath "$CFG" --port 8000
