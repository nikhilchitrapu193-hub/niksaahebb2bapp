#!/usr/bin/env node
// =============================================================================
// storage-files.js — copy every uploaded file out of Supabase Storage, check a
// copy, or put one back. No dependencies; Node 20 or newer.
//
// The nightly database backup (.github/workflows/backup.yml) holds the ROWS. The
// photos and documents people upload are not rows: they live in Supabase Storage
// (product-photos, delivery-pod, trip-photos, purchase-bills, customer-documents)
// and a database dump does not contain them. This is their backup.
//
//   node scripts/storage-files.js download <folder>
//       Every file in every bucket → <folder>/<bucket>/<path>, plus
//       <folder>/manifest.json (bucket, path, bytes, type, SHA-256 of each).
//   node scripts/storage-files.js verify <folder>
//       Re-reads every file and compares it with the manifest. No network.
//   node scripts/storage-files.js restore <folder> --confirm <project host>
//       Uploads every file back to the bucket and path it came from, replacing
//       what is there. The host must be typed out so a restore can never land
//       on the wrong project by accident.
//
// Needs two environment variables for download and restore:
//   SUPABASE_URL          https://<project-ref>.supabase.co
//   SUPABASE_SERVICE_KEY  a secret (service-role) key. It can read and write
//                         every file, so it lives only in GitHub Actions secrets
//                         or your own shell for the minute it is needed — never
//                         in this repository, never in web/.
//
// Used by .github/workflows/files-backup.yml. docs/runbook.md, "Restoring
// uploaded files", walks through a restore.
// =============================================================================

import { createHash } from 'node:crypto';
import { mkdir, readFile, writeFile, readdir, stat } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const PAGE = 1000;

/** A path we are willing to write inside the backup folder: no "..", no absolute paths, no empty parts. Pure. */
export function safePath(name) {
  const parts = String(name ?? '').split('/');
  return parts.length > 0 && parts.every((part) => part !== '' && part !== '.' && part !== '..' && !part.includes('\\') && !part.includes('\0'));
}

const encodePath = (path) => path.split('/').map(encodeURIComponent).join('/');
const sha256 = (buffer) => createHash('sha256').update(buffer).digest('hex');

function client({ url, key, fetchImpl = fetch }) {
  const base = `${String(url).replace(/\/+$/, '')}/storage/v1`;
  const headers = { Authorization: `Bearer ${key}`, apikey: key };
  async function call(path, init = {}) {
    const response = await fetchImpl(`${base}${path}`, { ...init, headers: { ...headers, ...(init.headers ?? {}) } });
    if (!response.ok) {
      const text = await response.text().catch(() => '');
      throw new Error(`${init.method ?? 'GET'} ${path} → ${response.status} ${text.slice(0, 200)}`);
    }
    return response;
  }
  return { call };
}

/** Every file in one bucket: [{ path, bytes, type }]. Folders are walked; a folder is a listing entry with no id. */
async function listBucket(api, bucket) {
  const files = [];
  const folders = [''];
  while (folders.length > 0) {
    const prefix = folders.pop();
    for (let offset = 0; ; offset += PAGE) {
      const response = await api.call(`/object/list/${encodeURIComponent(bucket)}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ prefix, limit: PAGE, offset, sortBy: { column: 'name', order: 'asc' } }),
      });
      const entries = await response.json();
      for (const entry of entries) {
        const path = prefix ? `${prefix}/${entry.name}` : entry.name;
        if (entry.id === null || entry.id === undefined) folders.push(path);
        else files.push({ path, bytes: Number(entry.metadata?.size ?? 0), type: entry.metadata?.mimetype ?? 'application/octet-stream' });
      }
      if (entries.length < PAGE) break;
    }
  }
  return files.sort((a, b) => a.path.localeCompare(b.path));
}

/** Copy everything out. Returns the manifest: { taken, project, files: [{ bucket, path, bytes, type, sha256 }], skipped: [...] }. */
export async function download({ url, key, dir, fetchImpl, log = console.log }) {
  const api = client({ url, key, fetchImpl });
  const buckets = await (await api.call('/bucket')).json();
  const manifest = { taken: new Date().toISOString(), project: new URL(url).host, files: [], skipped: [] };
  await mkdir(dir, { recursive: true });
  for (const bucket of buckets.map((b) => b.id).sort()) {
    const files = await listBucket(api, bucket);
    log(`${bucket}: ${files.length} file(s)`);
    for (const file of files) {
      if (!safePath(bucket) || !safePath(file.path)) {
        manifest.skipped.push({ bucket, path: file.path, reason: 'unsafe name' });
        continue;
      }
      const response = await api.call(`/object/authenticated/${encodeURIComponent(bucket)}/${encodePath(file.path)}`);
      const buffer = Buffer.from(await response.arrayBuffer());
      const target = join(dir, bucket, ...file.path.split('/'));
      await mkdir(dirname(target), { recursive: true });
      await writeFile(target, buffer);
      manifest.files.push({ bucket, path: file.path, bytes: buffer.length, type: response.headers.get('content-type') ?? file.type, sha256: sha256(buffer) });
    }
  }
  await writeFile(join(dir, 'manifest.json'), `${JSON.stringify(manifest, null, 2)}\n`);
  return manifest;
}

async function readManifest(dir) {
  return JSON.parse(await readFile(join(dir, 'manifest.json'), 'utf8'));
}

/** Compare the files on disk with the manifest. Returns { files, bytes, problems: [text] }. */
export async function verify({ dir }) {
  const manifest = await readManifest(dir);
  const problems = [];
  let bytes = 0;
  for (const file of manifest.files) {
    if (!safePath(file.bucket) || !safePath(file.path)) { problems.push(`${file.bucket}/${file.path}: unsafe name in the manifest`); continue; }
    try {
      const buffer = await readFile(join(dir, file.bucket, ...file.path.split('/')));
      bytes += buffer.length;
      if (sha256(buffer) !== file.sha256) problems.push(`${file.bucket}/${file.path}: the file does not match the manifest`);
    } catch { problems.push(`${file.bucket}/${file.path}: missing`); }
  }
  // …and nothing extra that the manifest does not know about.
  const known = new Set(manifest.files.map((f) => `${f.bucket}/${f.path}`));
  async function walk(folder, relative) {
    for (const name of await readdir(folder)) {
      const full = join(folder, name);
      const rel = relative ? `${relative}/${name}` : name;
      if ((await stat(full)).isDirectory()) await walk(full, rel);
      else if (rel !== 'manifest.json' && !known.has(rel)) problems.push(`${rel}: not in the manifest`);
    }
  }
  await walk(dir, '');
  return { files: manifest.files.length, bytes, problems };
}

/** Put every file back where it came from, replacing what is there. Returns the number uploaded. */
export async function restore({ url, key, dir, confirm, fetchImpl, log = console.log }) {
  const host = new URL(url).host;
  if (confirm !== host) throw new Error(`To restore into ${host}, add: --confirm ${host}`);
  const checked = await verify({ dir });
  if (checked.problems.length > 0) throw new Error(`This copy does not match its manifest, so nothing was uploaded:\n  ${checked.problems.join('\n  ')}`);
  const manifest = await readManifest(dir);
  const api = client({ url, key, fetchImpl });
  let uploaded = 0;
  for (const file of manifest.files) {
    const buffer = await readFile(join(dir, file.bucket, ...file.path.split('/')));
    await api.call(`/object/${encodeURIComponent(file.bucket)}/${encodePath(file.path)}`, {
      method: 'POST', headers: { 'Content-Type': file.type, 'x-upsert': 'true' }, body: buffer,
    });
    uploaded += 1;
  }
  log(`${uploaded} file(s) uploaded to ${host}`);
  return uploaded;
}

async function main(argv) {
  const [command, folder, ...rest] = argv;
  const usage = 'Usage: node scripts/storage-files.js download|verify <folder>   or   restore <folder> --confirm <project host>';
  if (!['download', 'verify', 'restore'].includes(command) || !folder) { console.error(usage); return 2; }
  const dir = resolve(folder);
  if (command === 'verify') {
    const result = await verify({ dir });
    console.log(`${result.files} file(s), ${result.bytes} bytes`);
    if (result.problems.length > 0) { console.error(`This copy is not complete:\n  ${result.problems.join('\n  ')}`); return 1; }
    console.log('Every file matches the manifest.');
    return 0;
  }
  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_KEY;
  if (!url || !key) { console.error('Set SUPABASE_URL and SUPABASE_SERVICE_KEY first (see the top of this file).'); return 2; }
  if (command === 'download') {
    const manifest = await download({ url, key, dir });
    const bytes = manifest.files.reduce((sum, file) => sum + file.bytes, 0);
    console.log(`${manifest.files.length} file(s), ${bytes} bytes, from ${manifest.project}`);
    if (manifest.skipped.length > 0) console.error(`Skipped ${manifest.skipped.length} file(s) with unsafe names: ${manifest.skipped.map((s) => `${s.bucket}/${s.path}`).join(', ')}`);
    return 0;
  }
  const at = rest.indexOf('--confirm');
  await restore({ url, key, dir, confirm: at >= 0 ? rest[at + 1] : undefined });
  return 0;
}

// Run only when called from the command line, not when a test imports the functions above.
if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main(process.argv.slice(2)).then((code) => { process.exitCode = code; }, (error) => { console.error(error.message); process.exitCode = 1; });
}

