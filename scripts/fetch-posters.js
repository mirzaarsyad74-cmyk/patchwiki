#!/usr/bin/env node
/**
 * Resolves exact Steam horizontal poster URLs (including newer hashed
 * store_item_assets URLs) for every unique AppID in index.json and caches
 * them in data/posters.json.
 *
 * Sources (in order):
 *   1. Existing data/posters.json cache
 *   2. CyberSteam Vault /api/games?appids=... (batch lookup)
 *   3. Steam Store API appdetails (header_image)
 *   4. Static Steam CDN HEAD probe fallback (fastly/cloudflare/akamai)
 */

const fs = require('fs');
const path = require('path');

const ROOT_DIR = path.join(__dirname, '..');
const INDEX_FILE = path.join(ROOT_DIR, 'index.json');
const DATA_DIR = path.join(ROOT_DIR, 'data');
const POSTERS_FILE = path.join(DATA_DIR, 'posters.json');
const VAULT_API = 'https://cybersteam-vault-haruo75-380b9ee3.apps.mistral.run/api/games';

const FORCE = process.argv.includes('--force');

function loadCache() {
  if (!FORCE && fs.existsSync(POSTERS_FILE)) {
    try {
      return JSON.parse(fs.readFileSync(POSTERS_FILE, 'utf8'));
    } catch {}
  }
  return {};
}

function saveCache(cache) {
  if (!fs.existsSync(DATA_DIR)) fs.mkdirSync(DATA_DIR, { recursive: true });
  const sorted = {};
  for (const k of Object.keys(cache).sort((a, b) => Number(a) - Number(b))) {
    sorted[k] = cache[k];
  }
  fs.writeFileSync(POSTERS_FILE, JSON.stringify(sorted, null, 2), 'utf8');
}

function sleep(ms) {
  return new Promise(r => setTimeout(r, ms));
}

async function fetchJsonWithTimeout(url, timeoutMs = 10000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const res = await fetch(url, {
      signal: ctrl.signal,
      headers: { 'Accept': 'application/json', 'User-Agent': 'PatchWiki-Poster-Fetcher/1.0' }
    });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

async function headOk(url, timeoutMs = 5000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const res = await fetch(url, { method: 'HEAD', signal: ctrl.signal });
    return res.ok;
  } catch {
    return false;
  } finally {
    clearTimeout(timer);
  }
}

async function resolveFromVault(appIds, cache) {
  let found = 0;
  const BATCH = 50;
  for (let i = 0; i < appIds.length; i += BATCH) {
    const slice = appIds.slice(i, i + BATCH);
    const url = `${VAULT_API}?appids=${slice.join(',')}&limit=60`;
    const data = await fetchJsonWithTimeout(url, 15000);
    const items = data?.items || data?.games || [];
    for (const item of items) {
      const id = String(item.appid ?? item.appId ?? '').trim();
      const poster = item.header_url || item.capsule_url || item.cover_url || item.hero_url || null;
      if (id && poster && !cache[id]) {
        cache[id] = poster;
        found++;
      }
    }
    process.stdout.write(`\r  [Vault] ${Math.min(i + BATCH, appIds.length)}/${appIds.length} checked (+${found} found)`);
    await sleep(100);
  }
  console.log('');
  return found;
}

async function resolveFromSteamApi(appIds, cache) {
  let found = 0;
  const CONCURRENCY = 6;
  let idx = 0;

  async function worker() {
    while (idx < appIds.length) {
      const myIdx = idx++;
      const id = appIds[myIdx];
      if (cache[id]) continue;
      const url = `https://store.steampowered.com/api/appdetails?appids=${encodeURIComponent(id)}&filters=basic`;
      const data = await fetchJsonWithTimeout(url, 8000);
      const entry = data?.[id];
      const img = entry?.success && entry?.data?.header_image ? entry.data.header_image : null;
      if (img) {
        cache[id] = img;
        found++;
      }
      if ((myIdx + 1) % 10 === 0 || myIdx === appIds.length - 1) {
        process.stdout.write(`\r  [Steam API] ${myIdx + 1}/${appIds.length} checked (+${found} found)`);
      }
      await sleep(120);
    }
  }

  await Promise.all(Array.from({ length: Math.min(CONCURRENCY, appIds.length) }, () => worker()));
  console.log('');
  return found;
}

async function probeStaticCdn(appIds, cache) {
  let found = 0;
  const CONCURRENCY = 8;
  let idx = 0;

  async function worker() {
    while (idx < appIds.length) {
      const myIdx = idx++;
      const id = appIds[myIdx];
      if (cache[id]) continue;
      const candidates = [
        `https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/${id}/header.jpg`,
        `https://cdn.cloudflare.steamstatic.com/steam/apps/${id}/header.jpg`,
        `https://cdn.akamai.steamstatic.com/steam/apps/${id}/header.jpg`,
        `https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/${id}/header.jpg`,
        `https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/${id}/capsule_616x353.jpg`,
      ];
      for (const c of candidates) {
        if (await headOk(c)) {
          cache[id] = c;
          found++;
          break;
        }
      }
      if ((myIdx + 1) % 10 === 0 || myIdx === appIds.length - 1) {
        process.stdout.write(`\r  [CDN Probe] ${myIdx + 1}/${appIds.length} checked (+${found} found)`);
      }
    }
  }

  await Promise.all(Array.from({ length: Math.min(CONCURRENCY, appIds.length) }, () => worker()));
  console.log('');
  return found;
}

async function main() {
  if (!fs.existsSync(INDEX_FILE)) {
    throw new Error('index.json not found. Run `node scripts/build.js` first.');
  }
  const idx = JSON.parse(fs.readFileSync(INDEX_FILE, 'utf8'));
  const allAppIds = [...new Set(idx.map(t => t.appId).filter(Boolean).map(String))];
  const cache = loadCache();
  const missing = allAppIds.filter(id => !cache[id]);

  console.log(`Total unique AppIDs: ${allAppIds.length} | Cached: ${allAppIds.length - missing.length} | To resolve: ${missing.length}`);
  if (missing.length === 0) {
    console.log('All AppIDs already cached in data/posters.json.');
    return;
  }

  console.log('Step 1: Fetching hashed header_url from CyberSteam Vault...');
  await resolveFromVault(missing, cache);
  saveCache(cache);

  const stillMissing1 = missing.filter(id => !cache[id]);
  if (stillMissing1.length > 0) {
    console.log(`Step 2: Checking Steam Store API for ${stillMissing1.length} remaining AppID(s)...`);
    await resolveFromSteamApi(stillMissing1, cache);
    saveCache(cache);
  }

  const stillMissing2 = missing.filter(id => !cache[id]);
  if (stillMissing2.length > 0) {
    console.log(`Step 3: Probing static Steam CDNs for ${stillMissing2.length} remaining AppID(s)...`);
    await probeStaticCdn(stillMissing2, cache);
    saveCache(cache);
  }

  const finalMissing = allAppIds.filter(id => !cache[id]);
  console.log(`\nDone! Resolved: ${allAppIds.length - finalMissing.length}/${allAppIds.length} posters.`);
  if (finalMissing.length > 0) {
    console.log(`Remaining without poster (${finalMissing.length}): ${finalMissing.slice(0, 20).join(', ')}${finalMissing.length > 20 ? ' ...' : ''}`);
  }
}

main().catch(err => {
  console.error('Poster fetch failed:', err.message || err);
  process.exit(1);
});
