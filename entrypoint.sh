#!/bin/sh
set -e
DATA=/home/node/app/data
mkdir -p "$DATA"
cd /home/node/app

# --- 0) offload fat third-party extensions to the image copy (frees the volume) ---
# image ships them in /opt/st-ext; volume keeps only per-user data. Idempotent, runs every boot.
EXTROOT="$DATA/default-user/extensions"
mkdir -p "$EXTROOT"
for n in LittleWhiteBox ST-Prompt-Template JS-Slash-Runner; do
  SRC="/opt/st-ext/$n"; DST="$EXTROOT/$n"
  [ -f "$SRC/manifest.json" ] || { echo "OFFLOAD skip $n (no image copy)"; continue; }
  if [ -L "$DST" ]; then
    echo "OFFLOAD $n already linked -> $(readlink "$DST")"
    continue
  fi
  if [ -d "$DST" ]; then
    echo "OFFLOAD $n: was $(du -sh "$DST" 2>/dev/null | awk '{print $1}') on volume, switching to image copy"
    rm -rf "$DST"
  fi
  ln -sfn "$SRC" "$DST"
  echo "OFFLOAD $n -> $SRC"
done

free_kb() { df -k "$DATA" 2>/dev/null | awk 'NR==2{print $4+0}'; }

# --- 0b) regenerable caches -> 1GB ephemeral container disk (free, wiped on redeploy = by design) ---
EPH=/opt/st-eph
mkdir -p "$EPH"
for d in _cache _webpack tmp; do
  DST="$DATA/$d"; mkdir -p "$EPH/$d"
  if [ -L "$DST" ]; then continue; fi
  if [ -d "$DST" ]; then cp -a "$DST/." "$EPH/$d/" 2>/dev/null || true; rm -rf "$DST"; fi
  ln -sfn "$EPH/$d" "$DST"
  echo "EPHEMERAL $d -> $EPH/$d"
done
echo "== EPH =="; df -h /tmp 2>/dev/null | tail -1 || true; df -h / 2>/dev/null | tail -1 || true; du -sh "$EPH" 2>/dev/null || true

echo "== DISK before =="; df -h "$DATA" 2>&1 | tail -2 || true

# --- 1) reclaim space: only regenerable data, never user chats/cards ---
rm -rf "$DATA/_errors"/* 2>/dev/null || true
ls -1t "$DATA"/default-user/backups/settings_*.json 2>/dev/null \
  | tail -n +6 | while read -r f; do rm -f "$f"; done || true

F=$(free_kb); echo "free_kb=$F"

# tier 1 (free < 150MB): regenerable caches + local backup zips beyond newest
if [ "$F" -lt 153600 ]; then
  echo "SPACE TIER1: purging caches"
  rm -rf "$DATA/_cache"/* 2>/dev/null || true
  rm -rf "$DATA/tmp"/* 2>/dev/null || true
  rm -f "$DATA"/access.log "$DATA"/content.log 2>/dev/null || true
  B="$DATA/default-user/backups"
  if [ -d "$B" ]; then
    ls -1t "$B"/*.zip 2>/dev/null | tail -n +2 | while read -r f; do rm -f "$f"; echo "rm $f"; done || true
  fi
fi

# tier 2 (free < 60MB): frontend bundle cache + extension git metadata (both re-creatable)
if [ "$F" -lt 61440 ]; then
  echo "SPACE TIER2: purging webpack cache + extension .git"
  rm -rf "$DATA/_webpack" 2>/dev/null || true
  find "$DATA/default-user/extensions" -maxdepth 3 -type d -name .git -prune -exec rm -rf {} + 2>/dev/null || true
  rm -rf "$DATA/_errors"/* 2>/dev/null || true
fi

echo "== DISK after purge =="; df -h "$DATA" 2>&1 | tail -1 || true
echo "== top dirs =="; du -sh "$DATA"/* 2>/dev/null | sort -h | tail -8 || true
echo "== default-user =="; du -sh "$DATA/default-user"/* 2>/dev/null | sort -h | tail -12 || true
echo "== extensions =="; du -sh "$DATA/default-user/extensions"/* 2>/dev/null | sort -h | tail -15 || true

# --- 1b) diagnostics: what is actually eating the volume ---
echo "== DIAG caches =="
for p in "$DATA/_cache" "$DATA/_webpack" "$DATA/tmp" "$DATA/_errors" "$DATA/default-user/backups"; do
  [ -e "$p" ] && echo "$(du -sh "$p" 2>/dev/null)"
done
echo "== DIAG backups files =="
ls -lhS "$DATA/default-user/backups" 2>/dev/null | head -8 || true
echo "== DIAG ext manifests =="
for m in "$DATA"/default-user/extensions/*/manifest.json; do
  [ -f "$m" ] && { echo "-- $m"; head -c 400 "$m"; echo; }
done 2>/dev/null || true
echo "== DIAG ext sizes =="
for d in "$DATA"/default-user/extensions/*/; do
  [ -d "$d" ] || continue
  echo "$(du -sh "$d" 2>/dev/null | awk '{print $1}')  $(basename "$d")  files=$(find "$d" -type f 2>/dev/null | wc -l)"
done
echo "== DIAG ext top files =="
find "$DATA/default-user/extensions" -type f -size +2M -printf '%s\t%p\n' 2>/dev/null | sort -rn | head -12 || true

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

# --- 4) S3/R2 sync: pull restore at boot, then background incremental push ---
if [ -n "$ST_S3_AK" ] && [ -n "$ST_S3_SK" ] && [ -f /opt/s3sync.js ]; then
  echo "S3SYNC: pull before start"
  node /opt/s3sync.js pull || echo "S3SYNC pull FAILED (continuing with local data)"
  node /opt/s3sync.js daemon >> /opt/st-eph/s3sync.log 2>&1 &
  echo "S3SYNC daemon started pid=$!"
else
  echo "S3SYNC: disabled (missing AK/SK)"
fi

exec node server.js --listen --configPath "$CFG" --port 8000
