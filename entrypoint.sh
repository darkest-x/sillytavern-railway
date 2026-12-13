#!/bin/sh
set -e
DATA=/home/node/app/data
mkdir -p "$DATA"
cd /home/node/app

free_kb() { df -k "$DATA" 2>/dev/null | awk 'NR==2{print $4+0}'; }

echo "== DISK before =="; df -h "$DATA" 2>&1 | tail -2 || true

# --- 1) reclaim space: only regenerable data, never user chats/cards ---
rm -rf "$DATA/_errors"/* 2>/dev/null || true
ls -1t "$DATA"/default-user/backups/settings_*.json 2>/dev/null \
  | tail -n +6 | while read -r f; do rm -f "$f"; done || true

F=$(free_kb); echo "free_kb=$F"
if [ "$F" -lt 51200 ]; then
  echo "LOW SPACE: purging caches"
  rm -rf "$DATA/_cache"/* 2>/dev/null || true
  rm -rf "$DATA/tmp"/* 2>/dev/null || true
  rm -rf "$DATA/_webpack" 2>/dev/null || true
  rm -f "$DATA"/access.log "$DATA"/content.log 2>/dev/null || true
  # local ST-WebDAV zips: keep newest only (remote WebDAV copy is the real backup)
  B="$DATA/default-user/backups"
  if [ -d "$B" ]; then
    ls -1t "$B"/*.zip 2>/dev/null | tail -n +2 | while read -r f; do rm -f "$f"; echo "rm $f"; done || true
  fi
  # extension git metadata is re-creatable and useless for serving
  find "$DATA/default-user/extensions" -maxdepth 3 -type d -name .git -prune -exec rm -rf {} + 2>/dev/null || true
fi

echo "== DISK after purge =="; df -h "$DATA" 2>&1 | tail -1 || true
echo "== top dirs =="; du -sh "$DATA"/* 2>/dev/null | sort -h | tail -8 || true
echo "== default-user =="; du -sh "$DATA/default-user"/* 2>/dev/null | sort -h | tail -12 || true
echo "== extensions =="; du -sh "$DATA/default-user/extensions"/* 2>/dev/null | sort -h | tail -15 || true

# --- 2) full restore from tarball (only when user dir is missing) ---
if [ -n "$BACKUP_URL" ] && [ ! -d "$DATA/default-user" ]; then
  echo "RESTORE: token_len=${#BACKUP_TOKEN} url=$BACKUP_URL"
  if [ -n "$BACKUP_TOKEN" ]; then
    wget --header "Authorization: Bearer $BACKUP_TOKEN" -O /tmp/backup.tgz "$BACKUP_URL" 2>&1 | tail -2 || true
    echo "DL size=$(wc -c < /tmp/backup.tgz 2>/dev/null)"
    tar -xzf /tmp/backup.tgz -C "$DATA" && echo "RESTORE OK" || echo "RESTORE FAILED"
  else
    wget -qO /tmp/backup.tgz "$BACKUP_URL" && \
      tar -xzf /tmp/backup.tgz -C "$DATA" && echo "RESTORE OK" || echo "RESTORE FAILED"
  fi
fi

# --- 3) config.yaml: dedupe plugin keys, rebuild from bootstrap if unparsable ---
CFG="$DATA/config.yaml"
[ -s "$CFG" ] || cp /opt/st-bootstrap.yaml "$CFG"

node - "$CFG" <<'NODE' || true
const fs = require('fs');
const cfg = process.argv[2];
const boot = '/opt/st-bootstrap.yaml';
let raw = '';
try { raw = fs.readFileSync(cfg, 'utf8'); } catch (e) { raw = ''; }
const seen = new Set();
const out = [];
for (const line of raw.split(/\r?\n/)) {
  const m = /^(enableServerPlugins(?:AutoUpdate)?)\s*:/.exec(line);
  if (m) {
    if (seen.has(m[1])) continue;
    seen.add(m[1]);
    out.push(m[1] + ': true');
    continue;
  }
  out.push(line);
}
if (!seen.has('enableServerPlugins')) out.push('enableServerPlugins: true');
let text = out.join('\n');
let ok = true, err = '';
try { require('/home/node/app/node_modules/yaml').parse(text); } catch (e) { ok = false; err = e.message; }
if (!ok) {
  console.log('config invalid after dedupe: ' + err + ' -> rebuild from bootstrap');
  try { fs.copyFileSync(cfg, cfg + '.broken'); } catch (e) {}
  try { text = fs.readFileSync(boot, 'utf8'); } catch (e) { console.log('bootstrap read failed: ' + e.message); }
}
try { fs.writeFileSync(cfg, text); console.log('config bytes=' + Buffer.byteLength(text)); }
catch (e) { console.log('config write FAILED: ' + e.message); }
NODE

exec node server.js --listen --configPath "$CFG" --port 8000
