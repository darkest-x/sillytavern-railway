#!/bin/sh
# SillyTavern Railway entrypoint
# 1) /data 无 config 则用 bootstrap 初始化
# 2) 环境变量覆盖关键配置（Railway 无 SFTP/exec，改配置 = set-variables + redeploy）
# 3) BACKUP_URL 指向 tar.gz 时，/data 为空则首启拉包解压（全量回灌，含聊天记录）
set -e
mkdir -p /home/node/app/data
cd /home/node/app

CFG=/home/node/app/data/config.yaml
[ -s "$CFG" ] || cp /opt/st-bootstrap.yaml "$CFG"

# 数据回灌：/data 为空（只有刚复制的 config）且设了 BACKUP_URL → 拉包解压
if [ -n "$BACKUP_URL" ] && [ ! -d /home/node/app/data/default-user ]; then
  echo "RESTORE: downloading $BACKUP_URL"
  wget -qO /tmp/backup.tgz "$BACKUP_URL" && \
    tar -xzf /tmp/backup.tgz -C /home/node/app/data && echo "RESTORE OK" || echo "RESTORE FAILED (continue with empty data)"
fi

# 环境变量覆盖（改密码/认证不进容器）
[ -n "$ST_WHITELIST_MODE" ] && sed -i "s/^whitelistMode:.*/whitelistMode: $ST_WHITELIST_MODE/" "$CFG"
[ -n "$ST_BASIC_AUTH_MODE" ] && sed -i "s/^basicAuthMode:.*/basicAuthMode: $ST_BASIC_AUTH_MODE/" "$CFG"
[ -n "$ST_BASIC_AUTH_USER" ] && sed -i "s/^  username:.*/  username: \"$ST_BASIC_AUTH_USER\"/" "$CFG"
[ -n "$ST_BASIC_AUTH_PASSWORD\" ] && sed -i "s/^  password:.*/  password: \"$ST_BASIC_AUTH_PASSWORD\"/" "$CGF"

exec node server.js --listen --configPath "$CFG" --port 8000
