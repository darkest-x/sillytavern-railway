#!/usr/bin/env node
/*
 * SillyTavern <-> R2/S3 sync. Uses only Node builtins (crypto + fetch), SigV4
 * copied verbatim from the verified pigallery2 r2driver implementation.
 *
 * Env: ST_S3_AK / ST_S3_SK / ST_S3_ENDPOINT / ST_S3_BUCKET / ST_S3_PREFIX
 *      ST_SYNC_DIR (default /home/node/app/data/default-user)
 *
 * Usage: node s3sync.js pull     # S3 -> local, once at boot (restore)
 *        node s3sync.js push     # local -> S3, incremental (size+mtime)
 *        node s3sync.js daemon   # loop push every ST_SYNC_INTERVAL sec
 */
'use strict';
const fs = require('fs');
const fsp = fs.promises;
const path = require('path');
const crypto = require('crypto');

const cfg = {
  ak: clean(process.env.ST_S3_AK || ''),
  sk: clean(process.env.ST_S3_SK || ''),
  endpoint: clean(process.env.ST_S3_ENDPOINT || '').replace(/\/+$/, ''),
  bucket: clean(process.env.ST_S3_BUCKET || 'pigallery2'),
  prefix: clean(process.env.ST_S3_PREFIX || 'st/'),
  region: clean(process.env.ST_S3_REGION || 'auto'),
};
const ROOT = process.env.ST_SYNC_DIR || '/home/node/app/data/default-user';
const STATE = path.join(ROOT, '.s3-state.json');
const INTERVAL = parseInt(process.env.ST_SYNC_INTERVAL || '30', 10);
// skip symlinks (image-backed extensions) and local-only backup archives
const SKIP_DIRS = new Set(['extensions', 'backups']);
const SKIP_FILES = new Set(['.s3-state.json']);
function clean(s) { return String(s).trim().replace(/^['"]|['"]$/g, ''); }

function hmac(key, data) { return crypto.createHmac('sha256', key).update(data).digest(); }
function sha256hex(data) { return crypto.createHash('sha256').update(data).digest('hex'); }
function rfc(s) { return encodeURIComponent(s).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase()); }
function encodeKey(key) { return key.split('/').map(rfc).join('/'); }

async function s3(method, key, opts) {
  opts = opts || {};
  const host = new URL(cfg.endpoint).host;
  const now = new Date().toISOString().replace(/[:-]|\.\d{3}/g, '');
  const datestamp = now.slice(0, 8);
  const payload = opts.body || null;
  const payloadHash = payload ? sha256hex(payload) : 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
  const pairs = (opts.query || []).slice().sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  const cq = pairs.map((p) => rfc(p[0]) + '=' + rfc(p[1])).join('&');
  const hdr = [];
  if (opts.contentType) hdr.push(['content-type', opts.contentType]);
  if (opts.range) hdr.push(['range', opts.range]);
  hdr.push(['host', host], ['x-amz-content-sha256', payloadHash], ['x-amz-date', now]);
  hdr.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  const ch = hdr.map((p) => p[0] + ':' + p[1] + '\n').join('');
  const signedHeaders = hdr.map((p) => p[0]).join(';');
  const pathEncoded = '/' + cfg.bucket + (key ? '/' + encodeKey(key) : '');
  const canonical = [method, pathEncoded, cq, ch, signedHeaders, payloadHash].join('\n');
  const scope = datestamp + '/' + cfg.region + '/s3/aws4_request';
  const sts = ['AWS4-HMAC-SHA256', now, scope, sha256hex(canonical)].join('\n');
  let k = hmac('AWS4' + cfg.sk, datestamp);
  k = hmac(k, cfg.region); k = hmac(k, 's3'); k = hmac(k, 'aws4_request');
  const sig = crypto.createHmac('sha256', k).update(sts).digest('hex');
  const headers = {
    'x-amz-date': now,
    'x-amz-content-sha256': payloadHash,
    authorization: 'AWS4-HMAC-SHA256 Credential=' + cfg.ak + '/' + scope +
      ', SignedHeaders=' + signedHeaders + ', Signature=' + sig,
  };
  if (opts.contentType) headers['content-type'] = opts.contentType;
  if (opts.range) headers.range = opts.range;
  const url = cfg.endpoint + pathEncoded + (cq ? '?' + cq : '');
  const r = await fetch(url, { method, headers, body: payload || undefined });
  return r;
}

async function listAll(prefix, delimiter) {
  let out = [], token = '';
  for (let page = 0; page < 5000; page++) {
    const q = [['list-type', '2'], ['prefix', prefix], ['max-keys', '1000']];
    if (delimiter) q.push(['delimiter', delimiter]);
    if (token) q.push(['continuation-token', token]);
    const r = await s3('GET', '', { query: q });
    if (!r.ok) throw new Error('LIST ' + r.status + ' ' + (await r.text()).slice(0, 200));
    const xml = await r.text();
    const re = /<(Key|CommonPrefixes)>(?:\s*<Prefix>)?([^<]+)/g;
    let m;
    const xmlDecode = (s) => s.replace(/&amp;/g, '&').replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'");
    while ((m = re.exec(xml))) out.push({ key: xmlDecode(m[2]), prefix: m[1] === 'CommonPrefixes' });
    const truncated = /<IsTruncated>true<\/IsTruncated>/.test(xml);
    const nt = /<NextContinuationToken>([^<]+)<\/NextContinuationToken>/.exec(xml);
    if (!truncated || !nt) break;
    token = nt[1];
  }
  return out;
}

async function getObject(key) {
  const r = await s3('GET', key);
  if (!r.ok) {
    if (r.status === 404) { console.log('S3SYNC skip missing ' + key); return null; }
    throw new Error('GET ' + key + ' -> ' + r.status);
  }
  return Buffer.from(await r.arrayBuffer());
}
async function putObject(key, buf, contentType) {
  const r = await s3('PUT', key, { body: buf, contentType: contentType || 'application/octet-stream' });
  if (!r.ok) throw new Error('PUT ' + key + ' -> ' + r.status + ' ' + (await r.text()).slice(0, 200));
}

function contentTypeFor(p) {
  const ext = path.extname(p).toLowerCase();
  return ({ '.json': 'application/json', '.png': 'image/png', '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg', '.webp': 'image/webp', '.gif': 'image/gif', '.txt': 'text/plain',
    '.md': 'text/markdown', '.yaml': 'text/yaml', '.yml': 'text/yaml' })[ext] || 'application/octet-stream';
}

async function walk(dir, base, out) {
  let ents;
  try { ents = await fsp.readdir(dir, { withFileTypes: true }); } catch (e) { return; }
  for (const e of ents) {
    const full = path.join(dir, e.name);
    const rel = base ? base + '/' + e.name : e.name;
    if (e.isSymbolicLink()) continue;
    if (e.isDirectory()) {
      if (SKIP_DIRS.has(e.name) && !base) continue; // skip top-level extensions/backups
      await walk(full, rel, out);
    } else if (e.isFile()) {
      if (SKIP_FILES.has(e.name)) continue;
      const st = await fsp.stat(full);
      out.push({ rel, size: st.size, mtime: Math.round(st.mtimeMs / 1000) });
    }
  }
}

function loadState() {
  try { return JSON.parse(fs.readFileSync(STATE, 'utf8')); } catch (e) { return {}; }
}
function saveState(s) {
  const tmp = STATE + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(s));
  fs.renameSync(tmp, STATE);
}

async function pull() {
  fs.mkdirSync(ROOT, { recursive: true });
  const objs = await listAll(cfg.prefix, '');
  let n = 0;
  for (const o of objs) {
    if (o.prefix || !o.key.startsWith(cfg.prefix)) continue;
    const rel = o.key.slice(cfg.prefix.length);
    if (!rel) continue;
    const dst = path.join(ROOT, rel);
    fs.mkdirSync(path.dirname(dst), { recursive: true });
    const buf = await getObject(o.key);
    if (!buf) continue;
    fs.writeFileSync(dst, buf);
    n++;
  }
  // Restore-only: overwrite local copies from S3, never delete local files.
  // Local disk is the live authority (ST writes there continuously); S3 is the
  // backup. Deleting local files not yet pushed would lose fresh writes.
  const local = [];
  await walk(ROOT, '', local);
  const state = {};
  for (const f of local) state[f.rel] = { size: f.size, mtime: f.mtime };
  saveState(state);
  console.log('S3SYNC pull: restored ' + n + ' objects, local files ' + local.length);
}

async function push() {
  const files = [];
  await walk(ROOT, '', files);
  const state = loadState();
  const next = {};
  let up = 0;
  for (const f of files) {
    next[f.rel] = { size: f.size, mtime: f.mtime };
    const old = state[f.rel];
    if (old && old.size === f.size && old.mtime === f.mtime) continue;
    const buf = await fsp.readFile(path.join(ROOT, f.rel));
    await putObject(cfg.prefix + f.rel, buf, contentTypeFor(f.rel));
    up++;
  }
  // deletions (only for keys we previously tracked)
  for (const rel of Object.keys(state)) {
    if (!next[rel]) {
      const r = await s3('DELETE', cfg.prefix + rel);
      if (!r.ok) console.log('S3SYNC delete failed ' + rel + ' -> ' + r.status);
      up++;
    }
  }
  saveState(next);
  return up;
}

async function main() {
  console.log('S3SYNC cfg bucket=' + cfg.bucket + ' prefix=' + cfg.prefix + ' root=' + ROOT +
    ' ak_len=' + cfg.ak.length + ' sk_len=' + cfg.sk.length);
  const mode = process.argv[2] || 'push';
  if (mode === 'pull') return pull();
  if (mode === 'push') { const n = await push(); console.log('S3SYNC push: ' + n + ' changed'); return; }
  if (mode === 'daemon') {
    for (;;) {
      try { const n = await push(); if (n) console.log('S3SYNC daemon: ' + n + ' changed'); }
      catch (e) { console.log('S3SYNC error: ' + e.message); }
      await new Promise((r) => setTimeout(r, INTERVAL * 1000));
    }
  }
}
main().catch((e) => { console.error('S3SYNC FATAL ' + e.stack); process.exit(1); });
