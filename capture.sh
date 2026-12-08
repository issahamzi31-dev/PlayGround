#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CAPTURE_URL="${CAPTURE_URL:?CAPTURE_URL must be an absolute URL}"
CAPTURE_DIR="${CAPTURE_DIR:?CAPTURE_DIR must be set}"

run_timed() {
  printf '+ '
  printf '%q ' "$@"
  printf '\n'
  /usr/bin/time -p "$@"
}

case "$CAPTURE_URL" in
  http://*|https://*) ;;
  *) echo 'CAPTURE_URL must begin with http:// or https://' >&2; exit 1 ;;
esac
run_timed mkdir -p "$CAPTURE_DIR"
cd "$PROJECT_DIR"
run_timed node - "$CAPTURE_URL" "$CAPTURE_DIR" <<'NODE'
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(path.join(process.cwd(), 'node_modules', 'playwright'));

const url = process.argv[2];
const output = path.resolve(process.argv[3]);
const candidates = [process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE, '/usr/bin/chromium-browser', '/usr/bin/chromium', '/usr/bin/google-chrome'].filter(Boolean);
const executablePath = candidates.find(candidate => { try { fs.accessSync(candidate, fs.constants.X_OK); return true; } catch { return false; } });
let browser;
let exitCode = 1;
function temporaryFailure(message) { console.error(`Temporary browser/navigation failure: ${message}`); exitCode = 75; }
function defect(message) { console.error(`Capture/rendering defect: ${message}`); exitCode = 1; }
(async () => {
  if (!executablePath) { temporaryFailure('No installed Chromium executable was found.'); return; }
  try {
    browser = await chromium.launch({ headless:true, executablePath, args:['--no-sandbox','--disable-dev-shm-usage','--use-gl=angle','--use-angle=swiftshader','--enable-webgl'] });
  } catch (error) { temporaryFailure(`Chromium could not start: ${error.message}`); return; }
  const page = await browser.newPage({ viewport:{ width:1440, height:900 }, deviceScaleFactor:1 });
  const pageErrors = [];
  page.on('pageerror', error => pageErrors.push(error.message));
  let response;
  try {
    console.log(`Opening exact capture URL: ${url}`);
    response = await page.goto(url, { waitUntil:'domcontentloaded', timeout:60000 });
    if (!response || response.status() >= 500) { temporaryFailure(`Navigation returned ${response ? response.status() : 'no response'}.`); return; }
    await page.locator('canvas').first().waitFor({ state:'visible', timeout:60000 });
    await page.waitForFunction(() => {
      const c = document.querySelector('canvas');
      return c && c.width > 0 && c.height > 0 && document.querySelectorAll('#hotbar .slot').length >= 7;
    }, null, { timeout:60000 });
    // Leave the start menu visible: forcing pointer lock is unnecessary for a
    // render check and can stall actionability on software-rendered WebGL.
    await page.waitForTimeout(1400);
    const renderState = await page.evaluate(() => {
      const canvas = document.querySelector('canvas');
      const gl = canvas && (canvas.getContext('webgl2') || canvas.getContext('webgl'));
      return { canvas:!!canvas, width:canvas?.width||0, height:canvas?.height||0, context:!!gl, hotbar:document.querySelectorAll('#hotbar .slot').length };
    });
    if (!renderState.canvas || renderState.width < 100 || renderState.height < 100 || !renderState.context || renderState.hotbar < 7) {
      defect(`The game did not render a usable scene: ${JSON.stringify(renderState)}`); return;
    }
    if (pageErrors.length) { defect(`Browser page error: ${pageErrors.join('; ')}`); return; }
    const desktop = path.join(output, 'final-desktop.png');
    await page.screenshot({ path:desktop, type:'png', timeout:60000 });
    if (fs.statSync(desktop).size < 5000) { defect('Desktop screenshot is unexpectedly small/blank.'); return; }
    await page.setViewportSize({ width:390, height:844 });
    await page.waitForTimeout(900);
    const mobileState = await page.evaluate(() => {
      const c = document.querySelector('canvas');
      return { width:c?.width||0, height:c?.height||0, mobileControls:getComputedStyle(document.querySelector('.mobile')).display !== 'none' };
    });
    if (mobileState.width < 100 || mobileState.height < 100 || !mobileState.mobileControls) {
      defect(`The mobile layout did not render correctly: ${JSON.stringify(mobileState)}`); return;
    }
    const mobile = path.join(output, 'final-mobile.png');
    await page.screenshot({ path:mobile, type:'png', timeout:60000 });
    if (fs.statSync(mobile).size < 3000) { defect('Mobile screenshot is unexpectedly small/blank.'); return; }
    console.log(`Captured rendered desktop (${fs.statSync(desktop).size} bytes) and mobile (${fs.statSync(mobile).size} bytes) views.`);
    exitCode = 0;
  } catch (error) {
    const message = error.message || String(error);
    if (/net::ERR_|Navigation timeout|Timeout.*goto|browser has been closed|Target page, context or browser has been closed|Protocol error.*Target closed/i.test(message)) temporaryFailure(message);
    else defect(message);
  } finally {
    if (browser) {
      try { await browser.close(); } catch (error) { console.error(`Browser cleanup warning: ${error.message}`); }
    }
  }
})().then(() => process.exit(exitCode)).catch(error => { console.error(error); process.exit(1); });
NODE
