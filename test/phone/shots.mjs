// Pictures of the phone's pages, at a phone's size, and a check that nothing on
// them is wider than it or too small to press.  Node and a Chrome, no packages:
//   node shots.mjs CHROME ADDRESS PAIRING-LINK OUT-DIR < STEPS
// STEPS is JSON: [{name, path, scheme?, run?, expect?, wait?, whole?}], RUN a script
// for the page and EXPECT what the page must say after it.
import { spawn } from 'node:child_process';
import { mkdtempSync, writeFileSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [chrome, address, pairing, out] = process.argv.slice(2);
const steps = JSON.parse(readFileSync(0, 'utf8'));
const home = mkdtempSync(join(tmpdir(), 'roost-chrome-'));
const browser = spawn(chrome, ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${home}`,
  '--no-first-run', '--no-sandbox', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
const endpoint = await new Promise((resolve, reject) => {
  let said = '';
  browser.stderr.on('data', (data) => {
    said += data;
    const found = said.match(/DevTools listening on (ws:\S+)/);
    if (found) resolve(found[1]);
  });
  setTimeout(() => reject(new Error(`Chrome did not start: ${said}`)), 20000);
});
const port = new URL(endpoint).port;
const [tab] = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).filter((one) => one.type === 'page');
const socket = new WebSocket(tab.webSocketDebuggerUrl);
await new Promise((resolve) => { socket.onopen = resolve; });
let count = 0;
const waiting = new Map();
const problems = [];
socket.onmessage = ({ data }) => {
  const message = JSON.parse(data);
  if (message.id) { waiting.get(message.id)(message); waiting.delete(message.id); }
  if (message.method === 'Runtime.exceptionThrown') problems.push(`script: ${message.params.exceptionDetails.exception?.description}`);
  if (message.method === 'Log.entryAdded' && message.params.entry.level === 'error') problems.push(`log: ${message.params.entry.text}`);
};
const call = (method, params = {}) => new Promise((resolve, reject) => {
  count += 1;
  waiting.set(count, (message) => (message.error ? reject(new Error(`${method}: ${message.error.message}`)) : resolve(message.result)));
  socket.send(JSON.stringify({ id: count, method, params }));
});
const evaluate = async (expression) => {
  const { result, exceptionDetails } = await call('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description || exceptionDetails.text);
  return result.value;
};
const pause = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });
const go = async (url) => {
  await call('Page.navigate', { url });
  for (let n = 0; n < 100; n += 1) {
    await pause(50);
    if (await evaluate('document.readyState') === 'complete') return;
  }
  throw new Error(`${url} did not load`);
};

await call('Page.enable');
await call('Runtime.enable');
await call('Log.enable');
await call('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 2, mobile: true });
await call('Emulation.setTouchEmulationEnabled', { enabled: true });
await go(pairing);
for (const { name, path, scheme = 'dark', run, expect, wait = 250, whole = false } of steps) {
  await call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: scheme }] });
  await go(address + path);
  if (run) await evaluate(run);
  // Where the script's own button leads, such as a form a browser sends.
  for (let n = 0; expect; n += 1) {
    await pause(200);
    if (await evaluate(`document.body && document.body.innerText.includes(${JSON.stringify(expect)})`).catch(() => false)) break;
    if (n === 75) { problems.push(`${name}: never said “${expect}”: ${await evaluate('document.body.innerText.slice(0, 300)')}`); break; }
  }
  await pause(wait);
  const wrong = await evaluate(`(() => {
    const wrong = [];
    if (document.documentElement.scrollWidth > innerWidth) wrong.push('wider than the phone: ' + document.documentElement.scrollWidth);
    for (const one of document.querySelectorAll('a.btn, button, summary, a.back, select, a.agent')) {
      const box = one.getBoundingClientRect();
      // What lies around a small button and is pressed as it is.
      const around = getComputedStyle(one, '::after');
      const more = around.position === 'absolute' ? Math.max(0, -parseFloat(around.top) - parseFloat(around.bottom)) || 0 : 0;
      if (box.width && box.height + more < 43.5) wrong.push('hard to press, ' + Math.round(box.height) + ' high: ' + one.textContent.trim().slice(0, 40));
    }
    return wrong;
  })()`);
  problems.push(...wrong.map((what) => `${name}: ${what}`));
  const { data } = await call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: whole });
  writeFileSync(join(out, `${name}.png`), Buffer.from(data, 'base64'));
  console.log(`shot ${name}`);
}
socket.close();
browser.kill();
for (const problem of problems) console.log(`PROBLEM ${problem}`);
process.exit(problems.length ? 1 : 0);
