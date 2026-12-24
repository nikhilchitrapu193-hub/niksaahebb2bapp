// =============================================================================
// update-ai-robots.js — refresh the list of AI crawlers that web/robots.txt
// turns away.
//
// New AI crawlers appear every few weeks. Their names are collected in the open
// list at https://github.com/ai-robots-txt/ai.robots.txt (MIT licence). This
// copies the current names into the marked block of web/robots.txt and says
// which names came and went. Everything outside the block is left alone.
//
//   npm run robots:update                      fetch the list and rewrite the block
//   npm run robots:update -- --check           say what would change; write nothing
//   npm run robots:update -- --from <file>     use a saved copy of the list
//
// Two names on the list are left out on purpose (KEEP_OUT below): blocking them
// would cost something ordinary people use, not an AI system.
//
// What this does and does not do: robots.txt states a wish. Well-behaved
// crawlers honour it; a crawler that ignores it is not stopped by it. Blocking
// at the network edge is a Cloudflare setting (docs/deployment.md).
// No dependencies: Node 20's own fetch.
// =============================================================================

import { readFile, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

export const SOURCE = 'https://raw.githubusercontent.com/ai-robots-txt/ai.robots.txt/main/robots.txt';
export const BEGIN = '# BEGIN AI CRAWLERS';
export const END = '# END AI CRAWLERS';

/**
 * Names on the upstream list that this site does NOT turn away, and why.
 *   Applebot             Apple's ordinary search crawler (Siri and Spotlight suggestions). Its AI-training
 *                        counterpart, Applebot-Extended, stays blocked; Apple documents that split.
 *   facebookexternalhit  fetches the title and picture shown when somebody shares a link to this site.
 */
export const KEEP_OUT = Object.freeze(['Applebot', 'facebookexternalhit']);

/** The crawler names in a robots.txt, in order, without duplicates. Pure. */
export function crawlerNames(robotsText) {
  const names = [];
  for (const line of String(robotsText ?? '').split(/\r?\n/)) {
    const match = /^\s*user-agent\s*:\s*(.+?)\s*$/i.exec(line);
    if (match && match[1] !== '*' && !names.includes(match[1])) names.push(match[1]);
  }
  return names;
}

/** The marked block for a list of names. `stamp` is a date or other note for the marker line. Pure. */
export function buildBlock(names, stamp) {
  const kept = names.filter((name) => !KEEP_OUT.includes(name));
  return [`${BEGIN} (${kept.length} names, list of ${stamp})`, ...kept.map((name) => `User-agent: ${name}`), 'Disallow: /', END].join('\n');
}

/** robots.txt with its marked block replaced. Throws if the markers are missing, so a hand edit cannot silently drop the list. Pure. */
export function replaceBlock(robotsText, block) {
  const start = robotsText.indexOf(BEGIN);
  const end = robotsText.indexOf(END);
  if (start < 0 || end < start) throw new Error(`web/robots.txt has lost its "${BEGIN}" … "${END}" markers. Restore them from git before running this.`);
  return robotsText.slice(0, start) + block + robotsText.slice(end + END.length);
}

async function main(argv) {
  const check = argv.includes('--check');
  const fromAt = argv.indexOf('--from');
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  const target = path.join(root, 'web', 'robots.txt');

  let upstream;
  if (fromAt >= 0) {
    upstream = await readFile(argv[fromAt + 1], 'utf8');
  } else {
    const response = await fetch(SOURCE);
    if (!response.ok) throw new Error(`Could not fetch the list (${response.status}). Try again later, or save it by hand and use --from <file>.`);
    upstream = await response.text();
  }
  const names = crawlerNames(upstream);
  if (names.length < 50) throw new Error(`The list has only ${names.length} names; it normally has over 150. Not touching robots.txt.`);

  const current = await readFile(target, 'utf8');
  const before = crawlerNames(current.slice(current.indexOf(BEGIN), current.indexOf(END)));
  const after = names.filter((name) => !KEEP_OUT.includes(name));
  const added = after.filter((name) => !before.includes(name));
  const removed = before.filter((name) => !after.includes(name));
  console.log(`AI crawlers turned away: ${before.length} now, ${after.length} on the current list.`);
  if (added.length) console.log(`  new: ${added.join(', ')}`);
  if (removed.length) console.log(`  gone: ${removed.join(', ')}`);
  if (!added.length && !removed.length) { console.log('  nothing to change.'); return; }
  if (check) { console.log('  --check: nothing written.'); return; }
  await writeFile(target, replaceBlock(current, buildBlock(names, new Date().toISOString().slice(0, 10))));
  console.log('  web/robots.txt updated. Commit it and push as usual.');
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).catch((error) => { console.error(error.message); process.exit(1); });
}
