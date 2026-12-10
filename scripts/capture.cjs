// Usage: node capture.cjs <before|after> <base-url>
//        node capture.cjs --probe     (check that a Playwright library and a browser can be found)
//        node capture.cjs --find-browser   (print the installed browser that would be used; for browser.sh)
// Reads $OUT_DIR/spec.json, writes $OUT_DIR/<phase>-<name>.png: one browser screen at
// the shot's viewport, as a visitor sees it, opened at the top or scrolled to the shot's area.
// The "after" phase also writes summary.tsv (see writeSummary).
//
// Playwright library: the first of playwright, playwright-core, @playwright/test found at
// <dir>/node_modules/<name> for the folders in $PW_SEARCH (start mode: the repo, then the skill's cache;
// links mode: the skill's cache only, never the current folder).
// Nowhere else: no parent folders, no global path, so a node_modules planted in a shared folder never runs.
// Links mode: <base-url> must be an http:// or https:// URL.
// Each page load waits at most 30s. A page that times out (in the warm-up visit or a shot) fails every shot
// on it at once, without waiting again. A shot fails if the page ends up on another host or a non-http(s)
// URL (a redirect off the site); localhost, 127.0.0.1 and [::1] count as one host.
// Browser: an open browser at $PW_BROWSER_URL (started by browser.sh), else $PW_EXECUTABLE, else
// Playwright's own Chromium, else an installed Chrome, Chromium, Edge or Brave. Nothing is downloaded here.
const fs = require('fs');
const path = require('path');

const OUT = process.env.OUT_DIR;

function loadPlaywright() {
  const dirs = (process.env.PW_SEARCH || '').split(path.delimiter).filter(Boolean);
  for (const name of ['playwright', 'playwright-core', '@playwright/test']) {
    for (const dir of dirs) {
      const p = path.join(path.resolve(dir), 'node_modules', name);
      if (fs.existsSync(path.join(p, 'package.json'))) { try { return require(p); } catch {} }
    }
  }
  return null;
}

function installedBrowsers() {
  const home = require('os').homedir();
  if (process.platform === 'darwin') {
    const apps = [
      'Google Chrome.app/Contents/MacOS/Google Chrome',
      'Chromium.app/Contents/MacOS/Chromium',
      'Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
      'Brave Browser.app/Contents/MacOS/Brave Browser',
    ];
    return apps.flatMap(a => [`/Applications/${a}`, `${home}/Applications/${a}`]);
  }
  if (process.platform === 'win32') {
    const roots = [process.env.PROGRAMFILES, process.env['PROGRAMFILES(X86)'], process.env.LOCALAPPDATA].filter(Boolean);
    const exes = ['Google/Chrome/Application/chrome.exe', 'Microsoft/Edge/Application/msedge.exe', 'Chromium/Application/chrome.exe'];
    return roots.flatMap(r => exes.map(e => path.join(r, e)));
  }
  return ['google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser', 'microsoft-edge', 'brave-browser']
    .flatMap(n => [`/usr/bin/${n}`, `/usr/local/bin/${n}`, `/snap/bin/${n}`]);
}

async function launch(pw) {
  const { chromium } = pw;
  // A browser already open outside the agent's sandbox: connect to it, never start one.
  const url = process.env.PW_BROWSER_URL;
  if (url) {
    // Only a browser on this machine: pages and screenshots must never go to a remote browser.
    let u = null;
    try { u = new URL(url); } catch {}
    if (!u || !/^(https?|wss?):$/.test(u.protocol) || u.username || u.password || !['127.0.0.1', 'localhost', '[::1]'].includes(u.hostname)) {
      throw new Error(`--browser-url must be on this machine (http://127.0.0.1:PORT, localhost or [::1]), not ${url}`);
    }
    try { return { browser: await chromium.connectOverCDP(url), name: `open browser at ${url}` }; } catch (e) {
      throw new Error(`could not connect to the browser at ${url} (start it with browser.sh start): ${String(e.message || e).split('\n')[0]}`);
    }
  }
  // Codex's macOS sandbox makes every browser abort on start (macOS shows "quit unexpectedly").
  if (process.env.CODEX_SANDBOX === 'seatbelt') throw new Error("the agent's sandbox cannot start a browser; use browser.sh start outside it and --browser-url");
  if (process.env.PW_EXECUTABLE) return { browser: await chromium.launch({ executablePath: process.env.PW_EXECUTABLE }), name: process.env.PW_EXECUTABLE };
  try { return { browser: await chromium.launch(), name: "Playwright's Chromium" }; } catch {}
  // Only the first installed browser is tried. If it cannot start (for example inside an agent's
  // sandbox), the others fail the same way, and each crash opens a "quit unexpectedly" dialog.
  const p = installedBrowsers().find(b => fs.existsSync(b));
  if (!p) throw new Error('no browser found: install Google Chrome (or Chromium/Edge), or set PW_EXECUTABLE to one');
  try { return { browser: await chromium.launch({ executablePath: p }), name: p }; } catch (e) {
    throw new Error(`${p} could not start: ${String(e.message || e).split('\n')[0]}`);
  }
}

// Dev servers draw their own tools on the page (Nuxt DevTools pill and its install prompt, Vue
// inspector, Next.js indicator, Astro toolbar). A visitor never sees them, so they are hidden in
// every shot: known selectors, plus any top-level element whose tag or id names dev tools.
const DEV_OVERLAYS = [
  '#nuxt-devtools-container', 'nuxt-devtools-frame', 'devframes-onboard', '#__vue-devtools-container__',
  '#__vue-inspector-container__', 'vue-inspector', 'nextjs-portal', '#__next-build-watcher',
  'astro-dev-toolbar', '#svelte-inspector-host',
];
async function hideOverlays(page, extra) {
  // `hide` (optional, per shot): selectors to remove, such as a cookie banner covering the change.
  const css = [...DEV_OVERLAYS, ...[].concat(extra || [])].join(',\n');
  await page.addStyleTag({ content: `${css} { display: none !important; }` }).catch(() => {});
  await page.evaluate(() => {
    for (const el of document.querySelectorAll('body > *')) {
      if (/devtools|devframe|dev-toolbar|vue-inspector|svelte-inspector|nextjs-portal/i.test(`${el.tagName} ${el.id}`)) el.style.setProperty('display', 'none', 'important');
    }
  }).catch(() => {});
}

// Load every picture before the shot. Pictures marked loading="lazy" are only fetched
// once they sit near the screen, so a page opened at the top and shot whole (or a quick
// scroll past them) shows an empty box where they belong: PR #346's footer logo was
// never requested. Switch them to eager and wait until each one has arrived or failed.
async function settleImages(page) {
  await page.evaluate(async () => {
    const imgs = [...document.images];
    for (const img of imgs) if (img.loading === 'lazy') img.loading = 'eager';
    await Promise.race([
      Promise.all(imgs.map(img => img.complete ? null : new Promise(r => { img.addEventListener('load', r, { once: true }); img.addEventListener('error', r, { once: true }); }))),
      new Promise(r => setTimeout(r, 15000)),
    ]);
    await document.fonts.ready;
  });
  return page.evaluate(() => [...document.images].filter(i => i.complete && i.naturalWidth === 0 && i.currentSrc).map(i => i.currentSrc));
}

// Wait for the network to go quiet, but not forever: dev servers and some sites keep a
// connection busy (polling, event streams), so "quiet" may never come.
const LOAD_TIMEOUT = 30000;
const settle = page => page.waitForLoadState('networkidle', { timeout: 10000 }).catch(() => {});

// The site a URL belongs to: host and port, with the loopback names treated as one.
const LOOPBACK = new Set(['localhost', '127.0.0.1', '[::1]']);
const siteOf = u => `${LOOPBACK.has(u.hostname) ? 'loopback' : u.hostname}:${u.port}`;
function checkSameSite(page, requested) {
  let now = null;
  try { now = new URL(page.url()); } catch {}
  if (!now || !/^https?:$/.test(now.protocol) || siteOf(now) !== siteOf(new URL(requested))) {
    throw new Error(`page went to another site: ${page.url()} (asked for ${requested})`);
  }
}
const isTimeout = e => /Timeout \d+ms exceeded/.test(String((e && e.message) || e));

async function closeBrowser(browser) {
  await Promise.race([
    browser.close(),
    new Promise(resolve => setTimeout(resolve, 10000)),
  ]);
}

function validateSpec(spec) {
  const shots = Array.isArray(spec.shots) ? spec.shots : [];
  const names = shots.map(shot => shot.name);
  const duplicates = [...new Set(names.filter((name, i) => names.indexOf(name) !== i))];
  if (duplicates.length) throw new Error(`duplicate shot names: ${duplicates.join(', ')}`);
  for (const shot of shots) {
    if (typeof shot.name !== 'string' || !/^[A-Za-z0-9-]+$/.test(shot.name)) throw new Error(`bad shot name: ${shot.name}`);
    if (!Array.isArray(shot.viewport) || shot.viewport.length !== 2 || shot.viewport.some(n => typeof n !== 'number' || !Number.isFinite(n) || n <= 0)) {
      throw new Error(`shot ${shot.name} needs "viewport": [positive width, positive height]`);
    }
    // A path stays on the page's own site: no other host, no file:// (an image could leak local files).
    if (shot.path !== undefined && (typeof shot.path !== 'string' || !/^\/(?![/\\])/.test(shot.path))) {
      throw new Error(`shot ${shot.name}: "path" must start with a single "/"`);
    }
  }
}

// After the "after" phase, write $OUT_DIR/summary.tsv, one line per shot:
//   name<TAB>OUT/after-<name>.png<TAB>OUT/before-<name>.png
//   name<TAB>OUT/after-<name>.png<TAB>BEFORE-MISSING<TAB>reason
//   name<TAB>FAILED<TAB>reason   when there is no after picture
function writeSummary(spec) {
  const read = f => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch { return null; } };
  const flat = s => String(s).replace(/\s+/g, ' ');
  const lines = spec.shots.map(({ name }) => {
    const after = `${OUT}/after-${name}.png`;
    if (!fs.existsSync(after)) {
      const note = read(`${OUT}/after-${name}.json`);
      return `${name}\tFAILED\t${flat((note && note.error) || 'no after picture was taken')}`;
    }
    const before = `${OUT}/before-${name}.png`;
    if (fs.existsSync(before)) return `${name}\t${after}\t${before}`;
    const note = read(`${OUT}/before-${name}.json`);
    if (!note) return `${name}\t${after}\tBEFORE-MISSING\tno before run (after only)`;
    const reason = !note.error || note.error.startsWith('area not found')
      ? 'not on the page before this change'
      : note.error === 'page returned HTTP 404'
        ? 'the page did not exist before this change (HTTP 404)'
        : `the before page could not be loaded: ${note.error}`;
    return `${name}\t${after}\tBEFORE-MISSING\t${flat(reason)}`;
  });
  fs.writeFileSync(`${OUT}/summary.tsv`, lines.join('\n') + '\n');
}

async function probe() {
  const pw = loadPlaywright();
  if (!pw) { console.log('no Playwright library found'); process.exit(3); }
  try {
    const { browser, name } = await launch(pw);
    await closeBrowser(browser);
    console.log(`ok\t${name}`);
    process.exit(0);
  } catch (e) { console.log(String(e.message || e).split('\n')[0]); process.exit(4); }
}

async function main() {
  const [phase, baseUrl] = process.argv.slice(2);
  let base = null;
  try { base = new URL(baseUrl); } catch {}
  if (!base || !/^https?:$/.test(base.protocol)) throw new Error(`only http:// or https:// URLs can be captured, not ${baseUrl}`);
  const pw = loadPlaywright();
  if (!pw) throw new Error('no Playwright library found');
  const spec = JSON.parse(fs.readFileSync(`${OUT}/spec.json`, 'utf8'));
  validateSpec(spec);
  const { browser } = await launch(pw);
  const local = /^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])([:/]|$)/.test(baseUrl);

  // A dev server builds each page on its first visit and may reload it once while doing so.
  // Visit each page once before any shot so the shots see the finished page.
  // A page that does not load in time is not tried again: its shots fail with this reason.
  const timedOut = new Map();
  if (local) {
    const warm = await browser.newPage();
    for (const p of new Set(spec.shots.map(s => s.path || '/'))) {
      const url = new URL(p, baseUrl).toString();
      try {
        await warm.goto(url, { waitUntil: 'load', timeout: LOAD_TIMEOUT });
      } catch (e) {
        if (isTimeout(e)) { timedOut.set(url, `page did not load within ${LOAD_TIMEOUT / 1000}s`); continue; }
      }
      await settle(warm);
    }
    await warm.close();
  }

  let failures = 0;
  for (const shot of spec.shots) {
    const [width, height] = shot.viewport;
    const areas = [].concat(shot.area || []);
    const url = new URL(shot.path || '/', baseUrl).toString();
    const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: shot.scale || 1 });
    const note = { phase, url, viewport: [width, height], found: false };
    const file = `${OUT}/${phase}-${shot.name}.png`;
    try {
      if (timedOut.has(url)) throw new Error(timedOut.get(url));
      let res;
      try {
        res = await page.goto(url, { waitUntil: 'load', timeout: LOAD_TIMEOUT });
      } catch (e) {
        if (!isTimeout(e)) throw e;
        timedOut.set(url, `page did not load within ${LOAD_TIMEOUT / 1000}s`);
        throw new Error(timedOut.get(url));
      }
      await settle(page);
      checkSameSite(page, url);
      if (res && res.status() >= 400) throw new Error(`page returned HTTP ${res.status()}`);
      if (phase === 'after' && shot.waitForText) {
        await page.getByText(shot.waitForText).first().waitFor({ timeout: 60000 });
      }
      await hideOverlays(page, shot.hide);
      await page.waitForTimeout(800);
      const broken = await settleImages(page);
      if (broken.length) note.brokenImages = broken;
      checkSameSite(page, url);   // again: a late redirect (meta refresh, script) may have moved it
      if (shot.fullPage) {
        // The whole page, top to bottom, for a side-by-side with a full-page mockup.
        await page.screenshot({ path: file, fullPage: true, animations: 'disabled' });
        note.found = true;
        note.fullPage = true;
      } else {
        const boxes = [];
        for (const sel of areas) {
          const loc = page.locator(sel).first();
          if ((await loc.count()) === 0) continue;
          const b = await loc.evaluate(el => {
            const r = el.getBoundingClientRect();
            return { top: r.top + scrollY, w: r.width, h: r.height };
          });
          if (b.w > 0 && b.h > 0) boxes.push(b);
        }
        if (boxes.length) {
          // One browser screen, exactly what a visitor sees: menu bar and all.
          // Opens at the top of the page; scrolls only when the area starts below the first screen.
          const top = Math.min(...boxes.map(b => b.top));
          const y = top < height * 0.6 ? 0 : Math.max(0, Math.floor(top - height * 0.2));
          await page.evaluate(y => window.scrollTo(0, y), y);
          await page.waitForTimeout(500);
          await settleImages(page);
          await hideOverlays(page, shot.hide);
          checkSameSite(page, url);
          await page.screenshot({ path: file, animations: 'disabled' });
          note.found = true;
          note.scrollY = y;
        } else {
          note.error = `area not found: ${areas.join(', ') || '(no area given)'}`;
        }
      }
    } catch (e) {
      const original = String(e.message || e).split('\n')[0];
      if (original.includes('ERR_HTTP_RESPONSE_CODE_FAILURE')) {
        try {
          const retry = await page.request.get(url);
          note.error = `page returned HTTP ${retry.status()}`;
        } catch {
          note.error = original;
        }
      } else {
        note.error = original;
      }
    }
    try { if (page.url() !== url) note.finalUrl = page.url(); } catch {}
    if (!note.found && phase === 'after') failures++;
    fs.writeFileSync(`${OUT}/${phase}-${shot.name}.json`, JSON.stringify(note, null, 2));
    console.log(`${phase} ${shot.name}: ${note.found ? 'ok' : note.error}`);
    await page.close();
  }
  await closeBrowser(browser);
  if (phase === 'after') writeSummary(spec);
  if (failures) console.log(`${failures} shot(s) had no after image`);
  process.exit(0);
}

if (process.argv[2] === '--find-browser') {
  console.log(installedBrowsers().find(b => fs.existsSync(b)) || '');
  process.exit(0);
}
(process.argv[2] === '--probe' ? probe() : main()).catch(e => { console.log(String(e.message || e).split('\n')[0]); process.exit(1); });
