#!/usr/bin/env node
/**
 * Posts a concise non-Nitro changelog to a Discord thread via webhook
 * ONLY when new or updated tutorial .md files are detected.
 */

const { execSync } = require('child_process');
const path = require('path');

const WEBHOOK_URL = (process.env.DISCORD_WEBHOOK_URL || '').trim();
const THREAD_ID = (process.env.DISCORD_ANNOUNCE_THREAD_ID || '1586415320317427945').trim();
const MAX_LEN = 1900;

function isRealContentChange(fpath) {
  try {
    const diff = execSync(`git diff HEAD -- ${JSON.stringify(fpath)}`, { encoding: 'utf8' });
    const changed = diff
      .split(/\r?\n/)
      .filter(l => (l.startsWith('+') && !l.startsWith('+++')) || (l.startsWith('-') && !l.startsWith('---')))
      .map(l => l.slice(1).trim())
      .filter(Boolean);
    if (changed.length === 0) return false;
    // Ignore changes that only touch frontmatter date/version/desc
    return changed.some(l => !/^(date|version|syncedAt)\s*:/i.test(l));
  } catch {
    return true;
  }
}

function getPrevSyncedFilenames() {
  try {
    const raw = execSync('git show HEAD:data/discord_sync_state.json', { encoding: 'utf8' });
    const state = JSON.parse(raw);
    const set = new Set();
    for (const item of Object.values(state.syncedItems || {})) {
      if (item && item.filename) set.add(item.filename);
    }
    return set;
  } catch {
    return new Set();
  }
}

function getChangedTutorials() {
  const out = execSync('git -c core.quotepath=false status --porcelain tutorials/', { encoding: 'utf8' });
  const prevSynced = getPrevSyncedFilenames();
  const added = [];
  const updated = [];
  const removed = [];

  for (const rawLine of out.split(/\r?\n/)) {
    if (rawLine.length < 4) continue;
    const status = rawLine.slice(0, 2);
    let fpath = rawLine.slice(3).trim();
    if (fpath.startsWith('"') && fpath.endsWith('"')) fpath = fpath.slice(1, -1);
    if (!fpath.endsWith('.md')) continue;

    const basename = path.basename(fpath);
    const name = path.basename(fpath, '.md');
    if (status.includes('D')) {
      removed.push(name);
    } else if (status.includes('?') || status.includes('A')) {
      // Ignore files that were already recorded in discord_sync_state.json
      if (prevSynced.has(basename)) continue;
      added.push(name);
    } else if (status.includes('M')) {
      if (isRealContentChange(fpath)) {
        updated.push(name);
      }
    }
  }

  return { added, updated, removed };
}

function buildMessage(added, updated, removed) {
  const lines = ['**PatchWiki Changelog**'];

  if (added.length > 0) {
    lines.push('', '**Added:**');
    for (const item of added) {
      const next = `- ${item}`;
      if (lines.join('\n').length + next.length + 1 > MAX_LEN - 80) {
        lines.push('- ... and more');
        break;
      }
      lines.push(next);
    }
  }

  if (updated.length > 0) {
    lines.push('', '**Updated:**');
    for (const item of updated) {
      const next = `- ${item}`;
      if (lines.join('\n').length + next.length + 1 > MAX_LEN - 40) {
        lines.push('- ... and more');
        break;
      }
      lines.push(next);
    }
  }

  if (removed.length > 0) {
    lines.push('', '**Removed:**');
    for (const item of removed) {
      const next = `- ${item}`;
      if (lines.join('\n').length + next.length + 1 > MAX_LEN) {
        lines.push('- ... and more');
        break;
      }
      lines.push(next);
    }
  }

  return lines.join('\n');
}

async function main() {
  if (!WEBHOOK_URL) {
    console.log('DISCORD_WEBHOOK_URL not set; skipping Discord announcement.');
    return;
  }

  const { added, updated, removed } = getChangedTutorials();
  if (added.length === 0 && updated.length === 0 && removed.length === 0) {
    console.log('No new, updated, or removed tutorials detected; skipping Discord announcement.');
    return;
  }

  const content = buildMessage(added, updated, removed);
  const url = `${WEBHOOK_URL}${WEBHOOK_URL.includes('?') ? '&' : '?'}thread_id=${encodeURIComponent(THREAD_ID)}`;

  const res = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ content }),
  });

  if (!res.ok) {
    const text = await res.text().catch(() => '');
    throw new Error(`Discord webhook failed (${res.status}): ${text}`);
  }

  console.log(`Posted changelog to Discord thread ${THREAD_ID} (${added.length} added, ${updated.length} updated, ${removed.length} removed).`);
}

main().catch(err => {
  console.error(err.message || err);
  process.exit(1);
});
