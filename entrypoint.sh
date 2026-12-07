#!/bin/sh
set -e
mkdir -p /home/node/app/data
cd /home/node/app
CFG=/home/node/app/data/config.yaml
[ -s "$CFG" ] || cp /opt/st-bootstrap.yaml "$CFG"
if [ -n "$BACKUP_URL" ] && [ ! -d /home/node/app/data/default-user ]; then
  echo "RESTORE: token_len=${#BACKUP_TOKEN} url=$BACKUP_URL"
  echo "RESTORE: downloading $BACKUP_URL"
  if [ -n "$BACKUP_TOKEN" ]; then
    wget --header "Authorization: Bearer $BACKUP_TOKEN" -O /tmp/backup.tgz "$BACKUP_URL" 2>&1 | tail -2
    echo "DL exit=$? size=$(wc -c < /tmp/backup.tgz)"
    tar -xzf /tmp/backup.tgz -C /home/node/app/data && echo "RESTORE OK" || echo "RESTORE FAILED"
  else
    wget -qO /tmp/backup.tgz "$BACKUP_URL" && \
      tar -xzf /tmp/backup.tgz -C /home/node/app/data && echo "RESTORE OK" || echo "RESTORE FAILED"
  fi
fi
# ST-WebDAV 需要服务端插件开关（每次启动强制 true，防止被规范化回写改掉）
grep -q '^enableServerPlugins:' "$CFG" && \
  sed -i 's/^enableServerPlugins:.*/enableServerPlugins: true/' "$CFG" || \
  printf 'enableServerPlugins: true\n' >> "$CFG"

exec node server.js --listen --configPath "$CFG" --port 8000
