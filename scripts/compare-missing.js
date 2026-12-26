#!/usr/bin/env node
/**
 * Compares CyberSteam Vault Support & DRM categories against index.json
 * and updates MISSING_GUIDES.md and the summary block in README.md.
 */

const fs = require('fs');
const path = require('path');

const ROOT_DIR = path.join(__dirname, '..');
const INDEX_FILE = path.join(ROOT_DIR, 'index.json');
const REPORT_FILE = path.join(ROOT_DIR, 'MISSING_GUIDES.md');
const README_FILE = path.join(ROOT_DIR, 'README.md');

const API_BASE = 'https://cybersteam-vault-haruo75-380b9ee3.apps.mistral.run/api/games';
const CATEGORIES = [
  { key: 'hypervisor', label: 'Hypervisor', param: 'badges=hypervisor' },
  { key: 'denuvo',     label: 'Denuvo',     param: 'badges=denuvo' },
  { key: 'bypass',     label: 'Bypass',     param: 'badges=bypass' },
  { key: 'online',     label: 'Online Co-op', param: 'badges=online' },
];

async function fetchCategory(param) {
  const results = [];
  let page = 1;
  while (page <= 50) {
    const url = `${API_BASE}?${param}&page=${page}&limit=60`;
    const res = await fetch(url, { headers: { 'Accept': 'application/json' } });
    if (!res.ok) throw new Error(`HTTP ${res.status} on ${url}`);
    const data = await res.json();
    const items = Array.isArray(data) ? data : (data.games || data.items || data.results || []);
    if (items.length === 0) break;
    results.push(...items);
    const totalPages = data.total_pages || data.totalPages || data.pages || 1;
    if (page >= totalPages || items.length < 60) break;
    page++;
  }
  return results;
}

function getAppId(item) {
  return String(item.appId ?? item.appid ?? item.app_id ?? item.steam_appid ?? item.id ?? '').trim();
}

function getTitle(item) {
  return String(item.name ?? item.title ?? item.game ?? 'Unknown').trim();
}

function updateReadme(summaryTable, updatedDate) {
  if (!fs.existsSync(README_FILE)) return;
  let readme = fs.readFileSync(README_FILE, 'utf8');
  const block = [
    '<!-- MISSING_GUIDES:START -->',
    `> **Auto-updated:** ${updatedDate} — see full checklist in [MISSING_GUIDES.md](./MISSING_GUIDES.md)`,
    '',
    summaryTable,
    '<!-- MISSING_GUIDES:END -->',
  ].join('\n');

  if (readme.includes('<!-- MISSING_GUIDES:START -->') && readme.includes('<!-- MISSING_GUIDES:END -->')) {
    readme = readme.replace(/<!-- MISSING_GUIDES:START -->[\s\S]*?<!-- MISSING_GUIDES:END -->/, block);
  } else {
    readme = readme.trimEnd() + `\n\n## Missing Guides Status\n\n${block}\n`;
  }
  fs.writeFileSync(README_FILE, readme, 'utf8');
}

async function main() {
  if (!fs.existsSync(INDEX_FILE)) {
    throw new Error('index.json not found. Run `node scripts/build.js` first.');
  }
  const idx = JSON.parse(fs.readFileSync(INDEX_FILE, 'utf8'));
  const hasId = new Set(idx.map(t => String(t.appId)).filter(Boolean));
  const updatedDate = new Date().toISOString().split('T')[0];

  const sections = [];
  const rows = [];
  let totalAll = 0;
  let missingAll = 0;

  for (const cat of CATEGORIES) {
    console.log(`Fetching ${cat.label}...`);
    const items = await fetchCategory(cat.param);
    const missing = items.filter(it => {
      const id = getAppId(it);
      return id && !hasId.has(id);
    });
    totalAll += items.length;
    missingAll += missing.length;
    rows.push(`| ${cat.label} | ${items.length} | **${missing.length}** |`);

    let sec = `## ${cat.label} (${missing.length} missing / ${items.length})\n`;
    if (missing.length === 0) {
      sec += '_All covered!_\n';
    } else {
      for (const it of missing) {
        sec += `- [ ] \`${getAppId(it)}\` — ${getTitle(it)}\n`;
      }
    }
    sections.push(sec);
    console.log(`  ${cat.label}: ${missing.length} missing / ${items.length}`);
  }

  const summaryTable = [
    '| Category | Total | Missing |',
    '|---|---:|---:|',
    ...rows,
    `| **Total** | **${totalAll}** | **${missingAll}** |`,
  ].join('\n');

  const report = [
    '# Missing Guides Report',
    '',
    `Auto-compared on **${updatedDate}** against \`index.json\` (${idx.length} tutorials / ${hasId.size} unique Steam AppIDs).`,
    '',
    '## Summary',
    '',
    summaryTable,
    '',
    '---',
    '',
    sections.join('\n---\n\n'),
  ].join('\n');

  fs.writeFileSync(REPORT_FILE, report, 'utf8');
  updateReadme(summaryTable, updatedDate);
  console.log('\nUpdated MISSING_GUIDES.md and README.md');
}

main().catch(err => {
  console.error('Compare failed:', err.message || err);
  process.exit(1);
});
