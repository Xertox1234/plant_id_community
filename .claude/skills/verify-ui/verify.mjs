#!/usr/bin/env node
// verify-ui (web): render one page of the React app at three widths and both
// themes, capture screenshots plus an accessibility snapshot of <main>, assert
// the expected text, and report console errors and horizontal overflow.
//
// node .claude/skills/verify-ui/verify.mjs --path / --expect "Bring your plant" \
//   --expect "What a visit looks like" [--out <dir>] [--base http://127.0.0.1:5174]
//
// Exit code: 0 PASS, 1 ISSUES, 2 could not run. It never blocks a commit.
import { createRequire } from 'node:module';
import { mkdirSync, writeFileSync } from 'node:fs';
import { join, resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';

const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(resolve(here, '../../../web/package.json'));
let chromium;
try {
  ({ chromium } = require('playwright'));
} catch {
  console.error('verify-ui: playwright not found under web/node_modules — run `npm ci` in web/.');
  process.exit(2);
}

const args = process.argv.slice(2);
const opt = (name, dflt) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : dflt;
};
const expects = args.flatMap((a, i) => (a === '--expect' ? [args[i + 1]] : []));
const base = opt('base', 'http://127.0.0.1:5174');
const path = opt('path', '/');
const out = resolve(opt('out', join(process.env.TMPDIR || tmpdir(), 'verify-ui')));
mkdirSync(out, { recursive: true });

const VIEWPORTS = [
  { name: 'phone', width: 375, height: 812 },
  { name: 'tablet', width: 768, height: 1024 },
  { name: 'desktop', width: 1440, height: 900 },
];
const THEMES = ['dark', 'light'];

// Installed Google Chrome first (no Playwright browser download needed), then
// Playwright's own Chromium.
let browser;
try {
  browser = await chromium.launch({ channel: 'chrome' });
} catch {
  try {
    browser = await chromium.launch();
  } catch (e) {
    console.error(`verify-ui: no browser could launch: ${e.message}`);
    process.exit(2);
  }
}

const issues = [];
const report = [];
for (const theme of THEMES) {
  for (const vp of VIEWPORTS) {
    const ctx = await browser.newContext({
      viewport: { width: vp.width, height: vp.height },
      reducedMotion: 'reduce',
    });
    await ctx.addInitScript((t) => localStorage.setItem('gt-mode', t), theme);
    const page = await ctx.newPage();
    const errors = [];
    page.on('console', (m) => m.type() === 'error' && errors.push(m.text()));
    page.on('pageerror', (e) => errors.push(e.message));
    const tag = `${vp.name}-${theme}`;
    try {
      await page.goto(base + path, { waitUntil: 'networkidle', timeout: 30000 });
    } catch (e) {
      console.error(`verify-ui: could not open ${base + path} (${e.message}). Is Vite running?`);
      process.exit(2);
    }
    const shot = join(out, `${tag}.png`);
    await page.screenshot({ path: shot, fullPage: true });
    const main = page.locator('main').first();
    const aria = (await main.count()) ? await main.ariaSnapshot() : await page.locator('body').ariaSnapshot();
    if (vp.name === 'desktop') writeFileSync(join(out, `aria-${theme}.yml`), aria);

    const missing = [];
    for (const text of expects) {
      if (!(await page.getByText(text, { exact: false }).first().isVisible().catch(() => false))) {
        missing.push(text);
      }
    }
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth
    );
    const errorState = await page
      .getByText(/something went wrong|failed to load|error boundary/i)
      .first()
      .isVisible()
      .catch(() => false);
    // Network errors from a stopped backend are expected for an anonymous
    // page; report them but do not fail on them.
    const appErrors = errors.filter((e) => !/Failed to load resource|ERR_CONNECTION_REFUSED/i.test(e));

    const row = { tag, shot, missing, overflow, errorState, consoleErrors: appErrors };
    report.push(row);
    if (missing.length) issues.push(`${tag}: missing ${missing.map((m) => `"${m}"`).join(', ')}`);
    if (overflow > 0) issues.push(`${tag}: page scrolls sideways by ${overflow}px`);
    if (errorState) issues.push(`${tag}: an error state is showing`);
    if (appErrors.length) issues.push(`${tag}: ${appErrors.length} console error(s): ${appErrors[0]}`);
    await ctx.close();
  }
}
await browser.close();

writeFileSync(join(out, 'report.json'), JSON.stringify({ path, expects, report, issues }, null, 2));
console.log(`verify-ui ${path}: ${issues.length ? 'ISSUES' : 'PASS'}  (captures in ${out})`);
for (const i of issues) console.log(`  - ${i}`);
process.exit(issues.length ? 1 : 0);
