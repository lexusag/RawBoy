// Runs the built Windows app as a user starts it and watches its page over the DevTools protocol:
//
//   node windows/tools/smoke.mjs windows/src-tauri/target/debug/rawboy-desktop.exe
//
// Opens a photo from the command line in Browse and from there in Pro, compares the native engine with WebAssembly on the photos in SMOKE_PHOTOS (a folder), and
// the neural networks in the app with those in the page,
// hands a folder to the running app by starting it again, closes the window. The engine's DLLs have to be beside the app. Prints
// how long each step took; ends with 1 when one fails. Changes only a temporary folder (and the app's own window state).
// Needs a debug build: only those open the port.
import { execFileSync, spawn } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';

const PORT = 9333;
// GitHub's slower machines draw a large photo, without a graphics card, in a minute and load the page in 40 s.
const PATIENCE_MS = 180_000;
/**
 * jpegli and libjxl calculate with whatever instructions the processor has, which round otherwise: these files needn't have the same
 * bytes, but their pictures may only be this far apart on average (white = 1). All others have to be the same.
 */
const APART = { JPEG: 0.0005, losslessJxl: 0, small: 0.002, micro: 0.002 };
/** The same for the networks, whose arithmetic is each processor's own. */
const NETWORKS_APART = { 'AI denoise': 0.001, Depth: 0.02 };
const exe = resolve(process.argv[2]);
const root = mkdtempSync(join(tmpdir(), 'rawboy-smoke-'));
const photos = join(root, 'photos');
mkdirSync(photos);
for (const name of ['Київ 1.png', 'b.png']) copyFileSync(resolve(import.meta.dirname, '../../web/public/icon-192.png'), join(photos, name));

const start = (...args) => spawn(exe, args, {
  stdio: 'inherit', env: { ...process.env, RAWBOY_DEVTOOLS_PORT: String(PORT) },
});

/** Waits until [test] gives something, and gives that. */
async function until(what, test, patience = PATIENCE_MS) {
  const from = performance.now();
  for (let last; ; await sleep(100)) {
    try {
      const value = await test();
      if (value) {
        console.log(`ok   ${what} (${Math.round(performance.now() - from)} ms)`);
        return value;
      }
    } catch (e) {
      last = e;
    }
    if (performance.now() - from > patience) throw new Error(`${what}: not within ${patience / 1000} s`, { cause: last });
  }
}

/** The DevTools protocol of the page at [address]. */
async function connect(address) {
  const socket = new WebSocket(address);
  await new Promise((ok, no) => Object.assign(socket, { onopen: ok, onerror: () => no(new Error('No answer from the page')) }));
  const waiting = new Map();
  socket.onmessage = ({ data }) => {
    const { id, result, error } = JSON.parse(data);
    waiting.get(id)?.(result ?? { exceptionDetails: { text: error?.message } });
    waiting.delete(id);
  };
  let id = 0;
  const send = async (method, params) => {
    const result = await new Promise((ok) => {
      waiting.set(++id, ok);
      socket.send(JSON.stringify({ id, method, params }));
    });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text);
    return result;
  };
  return {
    send,
    evaluate: async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true })).result.value,
    /** What the window shows of the photo, as a PNG. */
    async photo() {
      const clip = await page.evaluate(`(() => {
        const { x, y, width, height } = document.querySelector('.page:not(.hidden) canvas').getBoundingClientRect();
        return { x, y, width, height, scale: 1 };
      })()`);
      return (await send('Page.captureScreenshot', { clip })).data;
    },
  };
}

/** Whether Browse shows the photo [name] over its folder, with nothing left to load. */
const viewing = (name) => page.evaluate(`(() => {
  const viewer = document.querySelector('.page:not(.hidden) .rbv-viewer');
  const problem = viewer?.querySelector('[role=alert]')?.textContent;
  if (problem) throw new Error(problem);
  return viewer?.querySelector('canvas').ariaLabel.startsWith(${JSON.stringify(name)}) && !viewer.querySelector('.rbv-spinner');
})()`);

/** Presses a key without Ctrl on the page. */
const tap = (key, code = key) => page.evaluate(`document.body.dispatchEvent(new KeyboardEvent('keydown', { key: '${key}', code: '${code}', bubbles: true, cancelable: true }))`);

/** Opens [path] in Pro by starting the app again, and gives its picture once that stays the same. */
async function drawn(path, how) {
  const name = basename(path);
  await until(`${name} is open, by ${how}`, async () => {
    if (await page.evaluate(`document.querySelector('.pro-toolbar .name')?.textContent !== ${JSON.stringify(name)}`)) {
      const again = start('--open', path);
      await until('  the app takes it', () => again.exitCode === 0);
      await sleep(1000);
    }
    return page.evaluate(`document.querySelector('.pro-toolbar .name')?.textContent === ${JSON.stringify(name)} && !document.querySelector('.pro-toolbar [data-command=export]').disabled`);
  });
  let last;
  return until('  and drawn', async () => {
    await sleep(1000);
    // Over the photo for its first seconds.
    if (await page.evaluate(`document.querySelector('.page:not(.hidden) .zoom-hint.show') !== null`)) return null;
    const picture = await page.photo();
    if (picture === last) return picture;
    last = picture;
    return null;
  });
}

/** How far apart two pictures from `page.photo` are on average, white = 1: WebView2 may draw with other means after a crash. */
const apart = (a, b) => page.evaluate(`(async () => {
  const [a, b] = await Promise.all(${JSON.stringify([a, b])}.map(async (png) => {
    const picture = await createImageBitmap(new Blob([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))]));
    const context = new OffscreenCanvas(picture.width, picture.height).getContext('2d');
    context.drawImage(picture, 0, 0);
    return context.getImageData(0, 0, picture.width, picture.height).data;
  }));
  return a.length === b.length ? a.reduce((sum, value, i) => sum + Math.abs(value - b[i]), 0) / a.length / 255 : 1;
})()`);

/** Runs [script] and loads the page again. */
async function reload(script) {
  await page.evaluate(`${script}; location.reload()`);
  await until('the page is there again', () => page.evaluate(`document.readyState === 'complete' && document.querySelector('.pro-toolbar .name')?.textContent === 'RawBoy'`));
}

let page;
const app = start(join(photos, 'Київ 1.png'));
const ended = new Promise((ok) => app.on('exit', (code) => ok({ code })));
try {
  const findPage = async () => {
    const pages = await (await fetch(`http://127.0.0.1:${PORT}/json`)).json();
    const found = pages.find((p) => p.type === 'page' && p.url.endsWith('/desktop.html'));
    return found && connect(found.webSocketDebuggerUrl);
  };
  page = await until('the page is there', findPage);
  await until('it is cross-origin isolated', () => page.evaluate('crossOriginIsolated'));
  await until('the photo from the command line is open in Browse', () => viewing('Київ 1.png'));
  await tap('e', 'KeyE');
  await until('  and E opens it in Pro', () =>
    page.evaluate(`document.querySelector('.pro-toolbar .name')?.textContent === 'Київ 1.png' && !document.querySelector('.pro-toolbar [data-command=export]').disabled`));

  const folder = process.env.SMOKE_PHOTOS;
  const compared = folder ? readdirSync(folder).map((name) => join(folder, name)) : [];
  for (const path of compared) {
    const { different, native, wasm } = await page.evaluate(`rawboyCompareDecoders(${JSON.stringify(path)})`);
    if (different.length > 0) throw new Error(`${basename(path)}: native and WebAssembly differ in ${different.join(', ')}`);
    const ms = ({ open, draft }) => `${open} ms${draft ? `, draft ${draft} ms` : ''}`;
    console.log(`ok   ${basename(path)} decodes the same (native ${ms(native)}; WebAssembly ${ms(wasm)})`);
  }
  const raw = compared.findLast((path) => path.endsWith('.dng'));
  if (raw) {
    const out = join(root, 'written');
    mkdirSync(out);
    for (const what of ['Exports', 'Packed']) {
      const files = await page.evaluate(`rawboyCompare${what}(${JSON.stringify(raw)}, ${JSON.stringify(out)})`);
      for (const { file, difference, apart, native, wasm } of files) {
        const how = difference && `${difference}${apart ? `; the pictures ${apart.average.toFixed(6)} apart on average, ${apart.most.toFixed(4)} at most` : ''}`;
        // Not `>`: JSON makes null of NaN and Infinity.
        if (difference && !(apart?.average != null && apart.average <= APART[file])) throw new Error(`${file} of ${basename(raw)}: native and WebAssembly differ: ${how}`);
        console.log(`ok   ${file} is written ${how ? `with ${how}` : 'the same'} (native ${native} ms, WebAssembly ${wasm} ms)`);
      }
    }
    const left = readdirSync(out).filter((name) => name.endsWith('.tmp'));
    if (left.length > 0) throw new Error(`Left behind: ${left.join(', ')}`);
    rmSync(out, { recursive: true });
    for (const { network, average, most, native, web, by } of await page.evaluate(`rawboyCompareAi(${JSON.stringify(raw)})`)) {
      const how = `${average.toFixed(6)} apart on average, ${most.toFixed(4)} at most`;
      // Not `>`, as above.
      if (!(average != null && average <= NETWORKS_APART[network])) throw new Error(`${network}: the app and the page are ${how}`);
      console.log(`ok   ${network} is alike, ${how} (native ${native} ms, page ${web} ms${by ? `; ${by.join(', ')}` : ''})`);
    }
    const native = await drawn(raw, 'the native engine');
    await reload(`localStorage.setItem('rawboy.desktop.nativeEngine', 'off')`);
    if (await drawn(raw, 'WebAssembly') !== native) throw new Error('The two pictures differ');
    console.log('ok   and looks the same');
    await reload(`localStorage.removeItem('rawboy.desktop.nativeEngine')`);
    copyFileSync(raw, join(photos, basename(raw))); // for Auto: the pictures there are WebAssembly's
  }

  const second = start('--auto', photos, '--import-as', 'film');
  await until('a second start ends', () => second.exitCode === 0);
  await until('its folder is developed in Auto', () =>
    page.evaluate(`document.body.dataset.tab === 'auto' && document.querySelector('.page:not(.hidden) [data-command=export]')?.textContent.includes('(${raw ? 3 : 2})')`));
  if (process.env.SMOKE_SCREENSHOT) execFileSync('powershell', ['-NoProfile', '-File', join(import.meta.dirname, 'screenshot.ps1'), process.env.SMOKE_SCREENSHOT]);

  const key = (key, code, ctrlKey = false) => page.evaluate(`document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: '${key}', code: '${code}', ctrlKey: ${ctrlKey}, bubbles: true, cancelable: true }))`);
  await key('ArrowRight', 'ArrowRight');
  await key('Enter', 'Enter', true);
  await until('Ctrl+Enter opens a photo of it in Pro', () => page.evaluate(`document.body.dataset.tab === 'pro' && !document.querySelector('.pro-toolbar [data-command=export]').disabled`));
  await key('e', 'KeyE');
  await until('  and E gives it back to Auto', () => page.evaluate(`document.body.dataset.tab === 'auto' && document.querySelector('.page:not(.hidden)').innerText.includes('From Pro')`));
  await until('  which saves it beside the photo', () => readdirSync(photos).some((name) => name.endsWith('.xmp') && readFileSync(join(photos, name), 'utf8').includes('rawboy:Auto')));

  for (const [tab, name] of [['browser', 'Browse'], ['pack', 'Pack'], ['pro', 'Pro']]) {
    await until(`${name} opens`, () => page.evaluate(`(() => {
      if (document.body.dataset.tab === '${tab}') return document.querySelector('.page:not(.hidden) .app-switcher .active')?.textContent === '${name}';
      [...document.querySelectorAll('.page:not(.hidden) .app-switcher button')].find((b) => b.textContent === '${name}').click();
    })()`));
  }
  // The photo in Pro keeps a pixel for each of the screen's, whatever the interface size.
  const sized = (size) => until(`the interface is at ${size * 100} %, and the photo sharp`, () => page.evaluate(`(() => {
    const canvas = document.querySelector('.page:not(.hidden) .preview canvas');
    return Math.abs(devicePixelRatio / ${screen} - ${size}) < 0.01 && Math.abs(canvas.width - canvas.clientWidth * devicePixelRatio) < 2;
  })()`));
  const press = (key, code, shiftKey = false) => page.evaluate(`document.body.dispatchEvent(new KeyboardEvent('keydown', { key: '${key}', code: '${code}', ctrlKey: true, shiftKey: ${shiftKey}, bubbles: true, cancelable: true }))`);
  const screen = await page.evaluate('devicePixelRatio');
  const choose = async (size) => {
    if (!(await page.evaluate(`document.querySelector('.dialog[aria-label=Settings]') !== null`))) await press(',', 'Comma');
    await until(`${size} is there to choose`, () => page.evaluate(`(() => {
      const button = [...document.querySelectorAll('.dialog[aria-label=Settings] [role=radio]')].find((b) => b.textContent === '${size}');
      button?.click();
      return Boolean(button);
    })()`));
  };
  await drawn(join(photos, 'b.png'), 'the page');
  await press(']', 'BracketRight'); // turns the photo
  await until('the turn is saved beside the photo', () => existsSync(join(photos, 'b.xmp')) && readFileSync(join(photos, 'b.xmp'), 'utf8').includes('rotation'));
  const openName = () => page.evaluate(`document.querySelector('.pro-toolbar [data-command=export]').disabled ? null : document.querySelector('.pro-toolbar .name').textContent`);
  await until('the filmstrip shows the folder', () => page.evaluate(`document.querySelectorAll('.filmstrip button').length === ${raw ? 3 : 2} && document.querySelector('.filmstrip [aria-current]')?.title === 'b.png'`));
  await until('  with pictures', () => page.evaluate(`document.querySelectorAll('.filmstrip img').length === ${raw ? 3 : 2}`));
  await tap('ArrowRight');
  await until('the right arrow opens the next photo', async () => ![null, 'b.png'].includes(await openName()));
  await tap('ArrowLeft');
  await until('the left arrow goes back, to the saved turn', async () => (await openName()) === 'b.png'
    && page.evaluate(`document.querySelector('.toast')?.textContent.includes('b.xmp') ?? false`));
  const parts = (shown) => page.evaluate(`['.pro-toolbar', '.sidebar', '.filmstrip'].every((s) => (document.querySelector('.page:not(.hidden) ' + s).offsetHeight > 0) === ${shown})`);
  await until('the panel has its sections, or tabs in a narrow window', () => page.evaluate(`matchMedia('(min-width: 1100px) and (orientation: landscape)').matches
    ? document.querySelectorAll('.inspector-title').length === 9 && document.querySelector('.desktop-bar').scrollWidth <= document.querySelector('.desktop-bar').clientWidth
    : document.querySelector('.controls .tabs') !== null`));
  await tap('f', 'KeyF');
  await until('F shows the photo only', () => parts(false));
  await tap('Escape');
  await until('  and Esc brings the rest back', () => parts(true));
  await press('a', 'KeyA');
  await until('Ctrl+A picks the photos for an export', () => page.evaluate(`document.querySelector('.pro-toolbar [data-command=export]').textContent === 'Export ${raw ? 3 : 2}'`));
  await press('e', 'KeyE');
  await until('  which has their folder', () => page.evaluate(`document.querySelector('.dialog .export-place')?.textContent === ${JSON.stringify(photos)}`));
  await page.evaluate(`document.querySelector('.dialog .primary').click()`);
  // At full size, 24 MP of it: over a minute where there is no graphics card.
  await until('  and saves each beside its photo', () => page.evaluate(`document.querySelector('.batch-progress') === null`)
    .then((over) => over && ['Київ 1.png', 'b.png', ...(raw ? [basename(raw)] : [])].every((name) => existsSync(join(photos, name.replace(/\.[^.]+$/, '-rawboy.jpg'))))), 2 * PATIENCE_MS);
  const third = start(photos);
  await until('a folder opens in Browse, with its path at the top', () => third.exitCode === 0
    && page.evaluate(`[...document.querySelectorAll('.page:not(.hidden) .rbv-toolbar [title]')].some((e) => e.textContent === ${JSON.stringify(photos)})`));
  await until('  with pictures', () => page.evaluate(`(() => {
    const tiles = [...document.querySelectorAll('.page:not(.hidden) [role=option]')];
    return tiles.length > 2 && tiles.every((tile) => tile.querySelector('img')?.naturalWidth > 0);
  })()`));
  const shown = raw ? basename(raw) : 'b.png';
  const sidecar = join(photos, shown.replace(/\.[^.]+$/, '.xmp'));
  const fourth = start(join(photos, shown));
  await until(`${shown} opens over it`, async () => fourth.exitCode === 0 && viewing(shown));
  if (raw) {
    await tap('r', 'KeyR');
    await until('  developed by RawBoy', () => viewing(shown));
  }
  await tap('4', 'Digit4');
  await until('  and its rating is saved beside it', () => existsSync(sidecar) && /Rating(="|>)4/.test(readFileSync(sidecar, 'utf8')));
  await tap('Escape');
  await until('  and Esc closes it', () => page.evaluate(`document.querySelector('.rbv-viewer') === null`));
  if (raw) {
    // The next one before the last is developed, back and forth between R and the camera's pictures, and off to Auto.
    // Outside `photos`: creating a subfolder inside the watched folder triggers a reload that can race with opening it.
    const raws = join(root, 'raws');
    mkdirSync(raws);
    const names = ['1', '2', '3', '4'].map((name) => `${name}.dng`);
    for (const name of names) copyFileSync(raw, join(raws, name));
    const fifth = start(join(raws, names[0]));
    await until('one of four raws opens', async () => fifth.exitCode === 0 && viewing(names[0]));
    await page.evaluate(`{
      let last = performance.now();
      window.held = 0;
      setInterval(() => { held = Math.max(held, performance.now() - last); last = performance.now(); }, 20);
    }`);
    for (let i = 1; i < names.length; i++) {
      await tap('ArrowRight');
      await sleep(150);
    }
    await until('  three keys later the last is there', () => viewing(names.at(-1)));
    await tap('r', 'KeyR');
    await tap('ArrowLeft');
    await until('  and the one before, with the camera’s pictures again', () => viewing(names.at(-2)));
    await tap('r', 'KeyR');
    await tap('Escape');
    await press('a', 'KeyA');
    await press('A', 'KeyA', true);
    await until('  while a raw is developed, all go to Auto', () =>
      page.evaluate(`document.body.dataset.tab === 'auto' && document.querySelector('.page:not(.hidden) [data-command=export]')?.textContent.includes('(7)')`));
    console.log(`     the page was held up for ${Math.round(await page.evaluate('held'))} ms at most`);

    const packs = join(root, 'packs');
    mkdirSync(packs);
    for (const name of ['a.dng', 'b.dng']) copyFileSync(raw, join(packs, name));
    copyFileSync(sidecar, join(packs, 'a.xmp'));
    const sixth = start(packs);
    await until('two raws show in Browse', async () => sixth.exitCode === 0 && page.evaluate(`document.body.dataset.tab === 'browser' && document.querySelectorAll('.page:not(.hidden) [role=option]').length === 2`));
    await press('a', 'KeyA');
    await until('  and their menu sends them to Pack', () => page.evaluate(`(() => {
      const send = [...document.querySelectorAll('[role=menuitem]')].find((item) => item.textContent.startsWith('Send to RawBoy Packer'));
      if (send) send.click();
      else document.querySelector('.page:not(.hidden) [role=option] .rbv-picture')?.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 300, clientY: 300 }));
      return document.body.dataset.tab === 'pack';
    })()`));
    const pack = (files) => page.evaluate(`(() => {
      const button = document.querySelector('.packer-actions .primary');
      if (!button || button.disabled || !button.textContent.startsWith('Pack ${files}')) return false;
      button.click();
      return true;
    })()`);
    await until('  which packs them', () => pack('2 files'));
    await until('  and tells how far it is', () => page.evaluate(`/Packing… \\d+%/.test(document.querySelector('.packer-queue').textContent)`));
    await tap('Escape');
    await until('  Esc stops it', () => page.evaluate(`document.querySelector('.packer-progress') === null && document.querySelector('.packer-actions .primary') !== null`));
    const unfinished = readdirSync(packs).filter((name) => name.endsWith('.tmp'));
    if (unfinished.length > 0) throw new Error(`Left behind: ${unfinished.join(', ')}`);
    await until('  and packs the rest when asked again', () => pack(''));
    await until('  beside the raws, with the sidecar', () => page.evaluate(`document.querySelector('.packer-progress') === null`)
      .then((over) => over && ['a-packed.dng', 'a-packed.xmp', 'b-packed.dng'].every((name) => existsSync(join(packs, name)))));
  }
  await press('1', 'Digit1');
  await until('  and Pro is back with its photo', async () => (await page.evaluate(`document.body.dataset.tab === 'pro'`)) && (await openName()) === 'b.png');
  await choose('130%');
  await sized(1.3);
  await page.evaluate('location.reload()');
  await until('the page is there again', () => page.evaluate(`document.readyState === 'complete' && document.querySelector('.pro-toolbar .name')?.textContent === 'RawBoy'`));
  await until('  still at 130 %', () => page.evaluate(`Math.abs(devicePixelRatio / ${screen} - 1.3) < 0.01`));
  await choose('100%');
  await until('  and back at 100 %', () => page.evaluate(`Math.abs(devicePixelRatio / ${screen} - 1) < 0.01`));

  // Answers nothing, as there is no page any more.
  void page.send('Page.crash').catch(() => {});
  await sleep(2000);
  await until('the page comes back after a crash, and says so', async () => {
    page = await findPage();
    return page.evaluate(`document.querySelector('.rbv-notice')?.textContent.includes('stopped unexpectedly')`);
  });
  await page.evaluate(`[...document.querySelectorAll('.rbv-notice button')].find((button) => button.textContent === 'Show Report').click()`);
  const report = await until('  with a report of what happened', () => page.evaluate(`(() => {
    const text = document.querySelector('.rbv-report')?.textContent;
    return text?.includes('The page stopped') && text;
  })()`));
  if (!/ UTC (Viewer:|Decoding|Packing) /.test(report)) throw new Error(`The report has no steps: ${report}`);
  console.log(report.split('\n').slice(0, 9).map((line) => `     ${line}`).join('\n'));
  await page.evaluate(`[...document.querySelectorAll('.rbv-dialog button')].find((button) => button.textContent === 'Close').click()`);
  await until('  which closes', () => page.evaluate(`document.querySelector('.rbv-report') === null`));

  // As when the graphics driver is reset, or a frame takes too long. After a third time WebView2 draws no WebGL any more.
  const browser = await connect((await (await fetch(`http://127.0.0.1:${PORT}/json/version`)).json()).webSocketDebuggerUrl);
  const crashGraphics = () => browser.send('Browser.crashGpuProcess');
  const picture = await drawn(join(photos, 'b.png'), 'the page');
  // The message goes away again after some seconds, perhaps before the photo is back.
  await page.evaluate(`new MutationObserver(() => {
    window.toldOfGraphics ||= document.body.textContent.includes('Windows stopped the graphics and started them again');
  }).observe(document.body, { childList: true, subtree: true, characterData: true })`);
  await crashGraphics();
  await until('after its graphics crashed Pro shows the same', async () => (await apart(await page.photo(), picture)) < 0.01);
  await until('  and says so', () => page.evaluate('window.toldOfGraphics === true'));
  if (raw) {
    const developed = join(root, 'raws', '1.dng');
    await crashGraphics();
    start(developed);
    await until('after they crashed again Browse develops a raw', () => viewing(basename(developed)));
  }

  execFileSync('powershell', ['-NoProfile', '-Command', `if (-not (Get-Process -Id ${app.pid}).CloseMainWindow()) { exit 1 }`]);
  await until('the window closes without a question', async () => (await Promise.race([ended, sleep(50)]))?.code === 0);
} catch (e) {
  console.error('FAIL', e);
  console.error(await page?.evaluate('document.body.innerText').catch(() => ''));
  app.kill();
  process.exitCode = 1;
} finally {
  rmSync(root, { recursive: true, force: true, maxRetries: 5 });
}
// A socket to a page that is gone would keep Node here.
process.exit();
