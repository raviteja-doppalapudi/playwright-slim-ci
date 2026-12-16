#!/usr/bin/env node
// playwright-slim-ci smoke test (Node.js).
//
// Checks, in order:
//   1. Chromium launches (headless) and reports its version
//   2. Latin, CJK, emoji, Arabic and Devanagari text render with real fonts
//      (no tofu), verified through the DevTools protocol, not by eye
//   3. Screenshots are written and are valid PNGs
//   4. A Playwright trace can be recorded and saved
//   5. Several heavy pages render at once without a crash. Run the container
//      with --shm-size=64m to prove /dev/shm resilience.
//   6. Inside the image: the shipped font cache is used (no rescan on launch),
//      tini is PID 1, we are not root, browsers are readable
//
// Usage:
//   docker run --rm --shm-size=64m -v "$PWD/tests:/tests:ro" IMAGE node /tests/smoke-test.mjs
// Environment:
//   SMOKE_OUT        directory for screenshots/trace (default: /tmp/smoke-out)
//   SMOKE_PAGES      number of concurrent heavy pages for the shm test (default: 4)

import { createRequire } from 'node:module';
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import path from 'node:path';

const OUT = process.env.SMOKE_OUT || '/tmp/smoke-out';
const PAGES = Number.parseInt(process.env.SMOKE_PAGES || '4', 10);
const IN_IMAGE = existsSync('/etc/playwright-slim-ci/versions');

// Prefer the project's own playwright, then the copy baked into the image.
function loadPlaywright() {
  const bases = [path.join(process.cwd(), 'noop.js'), '/opt/playwright/noop.js'];
  for (const base of bases) {
    try {
      return createRequire(base)('playwright');
    } catch {
      // try next location
    }
  }
  throw new Error('Cannot resolve "playwright". Run inside the image or `npm i playwright` first.');
}

const results = [];
async function check(name, fn) {
  const started = Date.now();
  try {
    const detail = await fn();
    results.push({ name, ok: true, ms: Date.now() - started, detail: detail ?? '' });
  } catch (err) {
    results.push({ name, ok: false, ms: Date.now() - started, detail: err?.message ?? String(err) });
  }
}
function assert(cond, message) {
  if (!cond) throw new Error(message);
}
function isPng(file) {
  const buf = readFileSync(file);
  return buf.length > 100 && buf.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]));
}
function mountSizeMiB(mount) {
  try {
    const out = execFileSync('df', ['-Pk', mount], { encoding: 'utf8' }).trim().split('\n')[1];
    return Math.round(Number(out.split(/\s+/)[1]) / 1024);
  } catch {
    return null;
  }
}

// Per-user fontconfig caches. Fontconfig only writes these when it rejects the
// caches shipped in /var/cache/fontconfig and has to rescan the fonts.
function userFontCaches() {
  const base = process.env.XDG_CACHE_HOME || path.join(process.env.HOME || '/tmp', '.cache');
  try {
    return readdirSync(path.join(base, 'fontconfig')).filter((f) => f.includes('.cache-'));
  } catch {
    return [];
  }
}

// Each sample: text to render, and the font family we expect Chromium to pick.
const FONT_SAMPLES = [
  { id: 'latin', text: 'The quick brown fox jumps over the lazy dog', expect: /Liberation|Noto Sans|DejaVu|Noto Serif/i },
  { id: 'cjk-ja', lang: 'ja', text: '日本語のテキストを表示します', expect: /CJK|IPA|WenQuanYi/i },
  { id: 'cjk-zh', lang: 'zh-CN', text: '简体中文渲染测试', expect: /CJK|WenQuanYi/i },
  { id: 'cjk-ko', lang: 'ko', text: '한국어 글꼴 테스트', expect: /CJK|Noto Sans KR/i },
  { id: 'emoji', text: '😀🚀🎉👍🏽🇮🇳', expect: /Noto Color Emoji/i },
  { id: 'arabic', lang: 'ar', text: 'مرحبا بالعالم', expect: /Noto (Sans|Naskh|Kufi).*Arabic|Noto Sans Arabic/i },
  { id: 'devanagari', lang: 'hi', text: 'नमस्ते दुनिया', expect: /Noto (Sans|Serif) Devanagari/i },
];

const FONT_PAGE = `<!doctype html><meta charset="utf-8">
<style>body{font:28px sans-serif;margin:24px;background:#fff;color:#111} div{margin:8px 0}</style>
${FONT_SAMPLES.map((s) => `<div id="${s.id}"${s.lang ? ` lang="${s.lang}"` : ''}>${s.text}</div>`).join('\n')}`;

// A deliberately heavy page: big canvas, many layers and a large DOM.
const HEAVY_PAGE = `<!doctype html><meta charset="utf-8">
<style>.b{width:180px;height:180px;display:inline-block;will-change:transform;border-radius:12px}</style>
<canvas id="c" width="1600" height="1600"></canvas><div id="g"></div>
<script>
  const ctx = document.getElementById('c').getContext('2d');
  for (let i = 0; i < 2000; i++) {
    ctx.fillStyle = 'hsl(' + (i % 360) + ',80%,50%)';
    ctx.fillRect((i * 37) % 1600, (i * 91) % 1600, 120, 120);
  }
  const g = document.getElementById('g');
  for (let i = 0; i < 400; i++) {
    const d = document.createElement('div');
    d.className = 'b';
    d.style.background = 'linear-gradient(' + i + 'deg, #f06, #48f)';
    d.textContent = '🚀 ' + i;
    g.appendChild(d);
  }
</script>`;

async function main() {
  mkdirSync(OUT, { recursive: true });
  const { chromium } = loadPlaywright();
  const pwVersion = (() => {
    for (const base of [path.join(process.cwd(), 'noop.js'), '/opt/playwright/noop.js']) {
      try {
        return createRequire(base)('playwright/package.json').version;
      } catch {
        // next
      }
    }
    return 'unknown';
  })();

  console.log(`playwright-slim-ci smoke test: playwright ${pwVersion}, node ${process.version}`);
  console.log(`/dev/shm: ${mountSizeMiB('/dev/shm') ?? '?'} MiB, output: ${OUT}`);

  const fontCachesBefore = new Set(userFontCaches());
  let browser;
  await check('chromium launches', async () => {
    const t0 = Date.now();
    browser = await chromium.launch();
    return `Chromium ${browser.version()} in ${Date.now() - t0} ms`;
  });
  if (!browser) return finish();

  // Root can write to the system cache, so a rescan would go unnoticed there.
  if (IN_IMAGE && process.getuid() !== 0) {
    await check('image: shipped font cache is used', async () => {
      const rebuilt = userFontCaches().filter((f) => !fontCachesBefore.has(f));
      assert(rebuilt.length === 0, `Chromium rescanned fonts and wrote ${rebuilt.length} cache files`);
      return 'no rescan on launch';
    });
  }

  const context = await browser.newContext({ viewport: { width: 1000, height: 700 }, deviceScaleFactor: 1 });
  await context.tracing.start({ screenshots: true, snapshots: true });
  const page = await context.newPage();

  await check('fonts: Noto/Liberation coverage, no tofu', async () => {
    await page.setContent(FONT_PAGE);
    await page.evaluate(() => document.fonts.ready);
    const cdp = await context.newCDPSession(page);
    await cdp.send('DOM.enable');
    await cdp.send('CSS.enable');
    const { root } = await cdp.send('DOM.getDocument', { depth: -1 });
    const used = [];
    const failures = [];
    for (const sample of FONT_SAMPLES) {
      const { nodeId } = await cdp.send('DOM.querySelector', { nodeId: root.nodeId, selector: `#${sample.id}` });
      const { fonts } = await cdp.send('CSS.getPlatformFontsForNode', { nodeId });
      const families = fonts.filter((f) => f.glyphCount > 0).map((f) => f.familyName);
      used.push(`${sample.id}=${[...new Set(families)].join('+') || 'none'}`);
      if (!families.some((f) => sample.expect.test(f))) failures.push(`${sample.id} rendered with [${families.join(', ')}]`);
    }
    await cdp.detach();
    assert(failures.length === 0, `missing fonts: ${failures.join('; ')}`);
    return used.join(' ');
  });

  await check('screenshot (viewport + full page)', async () => {
    const vp = path.join(OUT, 'fonts.png');
    const full = path.join(OUT, 'fonts-full.png');
    await page.screenshot({ path: vp });
    await page.screenshot({ path: full, fullPage: true });
    assert(isPng(vp) && isPng(full), 'screenshot is not a valid PNG');
    return `${statSync(vp).size} B, ${statSync(full).size} B`;
  });

  await check('emoji renders in colour', async () => {
    // Draw the emoji on a canvas and look for saturated pixels; a monochrome
    // fallback font would only produce greys.
    const coloured = await page.evaluate(() => {
      const c = document.createElement('canvas');
      c.width = 64; c.height = 64;
      const ctx = c.getContext('2d');
      ctx.font = '48px "Noto Color Emoji"';
      ctx.textBaseline = 'top';
      ctx.fillText('🚀', 4, 4);
      const { data } = ctx.getImageData(0, 0, 64, 64);
      let n = 0;
      for (let i = 0; i < data.length; i += 4) {
        const [r, g, b, a] = [data[i], data[i + 1], data[i + 2], data[i + 3]];
        if (a > 0 && Math.max(r, g, b) - Math.min(r, g, b) > 40) n++;
      }
      return n;
    });
    assert(coloured > 50, `only ${coloured} coloured pixels`);
    return `${coloured} coloured pixels`;
  });

  await check(`heavy pages x${PAGES} (shm resilience)`, async () => {
    const pages = await Promise.all(Array.from({ length: PAGES }, () => context.newPage()));
    const sizes = await Promise.all(
      pages.map(async (p, i) => {
        await p.setContent(HEAVY_PAGE);
        const file = path.join(OUT, `heavy-${i}.png`);
        await p.screenshot({ path: file, fullPage: true, timeout: 60_000 });
        assert(isPng(file), `heavy-${i}.png invalid`);
        return statSync(file).size;
      }),
    );
    await Promise.all(pages.map((p) => p.close()));
    assert(browser.isConnected(), 'browser crashed');
    return `${PAGES} full-page screenshots, largest ${Math.max(...sizes)} B, /dev/shm ${mountSizeMiB('/dev/shm') ?? '?'} MiB`;
  });

  await check('trace recorded', async () => {
    const file = path.join(OUT, 'trace.zip');
    await context.tracing.stop({ path: file });
    const size = statSync(file).size;
    const head = readFileSync(file).subarray(0, 2).toString('latin1');
    assert(head === 'PK' && size > 1000, 'trace.zip is not a valid zip');
    return `${size} B`;
  });

  await context.close();
  await browser.close();

  if (IN_IMAGE) {
    await check('image: tini is PID 1', async () => {
      const comm = readFileSync('/proc/1/comm', 'utf8').trim();
      // With --init (docker-init) or Kubernetes shareProcessNamespace PID 1 differs; allow those.
      assert(['tini', 'docker-init'].includes(comm) || process.env.SMOKE_SKIP_PID1 === '1', `PID 1 is "${comm}"`);
      return comm;
    });
    await check('image: non-root and browsers readable', async () => {
      const uid = process.getuid();
      const browsers = process.env.PLAYWRIGHT_BROWSERS_PATH || '/ms-playwright';
      assert(existsSync(browsers), `${browsers} missing`);
      assert(uid !== 0 || process.env.SMOKE_ALLOW_ROOT === '1', 'running as root');
      assert(process.env.PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD === '1', 'PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD not set');
      return `uid=${uid}`;
    });
  }

  finish();
}

function finish() {
  const width = Math.max(...results.map((r) => r.name.length));
  console.log('');
  for (const r of results) {
    console.log(`${r.ok ? 'PASS' : 'FAIL'}  ${r.name.padEnd(width)}  ${String(r.ms).padStart(6)} ms  ${r.detail}`);
  }
  const failed = results.filter((r) => !r.ok).length;
  console.log(`\n${results.length - failed}/${results.length} checks passed`);
  process.exit(failed === 0 && results.length > 0 ? 0 : 1);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
