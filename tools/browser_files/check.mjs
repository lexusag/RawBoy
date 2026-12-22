// Clicks through what RawBoy Web does with folders in Chrome: the Browser tab (open, rate, bin, restore, undo, reopen,
// a dropped folder, refused and lost folders), the LUT folder, exports and Auto's preview cache. The page's own storage
// (OPFS) stands in for the folder pickers: its folders are the same handles a picked folder gives.
//
//   cd web && npm run dev            # in another terminal (restart it after editing engine files)
//   node tools/browser_files/check.mjs [--url http://localhost:5173/]
//
// Needs playwright-core (kept outside the repo, see CLAUDE.md) and the installed Chrome, or playwright's own Chromium.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { join } from 'node:path';

async function launch() {
  try {
    const { chromium } = createRequire(join(process.env.HOME, 'node_modules', 'x.js'))('playwright-core');
    return await chromium.launch({ channel: 'chrome' });
  } catch {
    return createRequire(import.meta.url)('playwright').chromium.launch();
  }
}

const at = process.argv.indexOf('--url');
const url = at < 0 ? 'http://localhost:5173/' : process.argv[at + 1];
const browser = await launch();
const page = await browser.newPage({ viewport: { width: 1400, height: 900 } });
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));

await page.addInitScript(() => {
  const root = () => navigator.storage.getDirectory();
  const fake = {
    calls: [],
    /** The folder the next picker answers; null = cancelled. */
    pick: null,
    async make(name, files) {
      const dir = await (await root()).getDirectoryHandle(name, { create: true });
      for (const [path, contents] of Object.entries(files)) {
        const parts = path.split('/');
        let d = dir;
        for (const p of parts.slice(0, -1)) d = await d.getDirectoryHandle(p, { create: true });
        const w = await (await d.getFileHandle(parts.at(-1), { create: true })).createWritable();
        await w.write(contents);
        await w.close();
      }
    },
    async tree(name, dir, prefix = '') {
      dir ??= await (await root()).getDirectoryHandle(name);
      const names = [];
      for await (const h of dir.values()) names.push(...(h.kind === 'file' ? [prefix + h.name] : await fake.tree('', h, `${prefix}${h.name}/`)));
      return names.sort();
    },
    async text(name, file) {
      return (await (await (await (await root()).getDirectoryHandle(name)).getFileHandle(file)).getFile()).text();
    },
    async remove(name) {
      await (await root()).removeEntry(name, { recursive: true });
    },
    /** A JPEG of one colour. */
    async photo(colour) {
      const c = new OffscreenCanvas(300, 200);
      const g = c.getContext('2d');
      g.fillStyle = colour;
      g.fillRect(0, 0, 300, 200);
      return c.convertToBlob({ type: 'image/jpeg' });
    },
  };
  window.fake = fake;
  window.showDirectoryPicker = async (options) => {
    fake.calls.push({ id: options.id, mode: options.mode, startIn: options.startIn?.name ?? null });
    if (!fake.pick) throw new DOMException('The user aborted a request.', 'AbortError');
    return (await root()).getDirectoryHandle(fake.pick);
  };
  localStorage.setItem('rawboy.tab', localStorage.getItem('rawboy.tab') ?? 'browser');
});

let passed = 0;
async function check(what, work) {
  try {
    await work();
    passed++;
    console.log(`ok    ${what}`);
  } catch (e) {
    process.exitCode = 1;
    console.log(`FAIL  ${what}\n      ${String(e.message).split('\n').slice(0, 12).join('\n      ')}`);
  }
}
const tree = (name) => page.evaluate((n) => window.fake.tree(n), name);
const text = (name, file) => page.evaluate(([n, f]) => window.fake.text(n, f), [name, file]);
const lastCall = () => page.evaluate(() => window.fake.calls.at(-1));
const pick = (name) => page.evaluate((n) => void (window.fake.pick = n), name);
async function until(get, expected) {
  let got;
  for (let i = 0; i < 50; i++) {
    got = await get();
    try {
      assert.deepEqual(got, expected);
      return;
    } catch {
      await page.waitForTimeout(100);
    }
  }
  assert.deepEqual(got, expected);
}
const browserTab = async () => {
  await page.goto(url);
  const tab = page.getByRole('button', { name: 'Browser', exact: true }).or(page.getByRole('tab', { name: 'Browser', exact: true })).first();
  if (await tab.count()) await tab.click();
};
const openButton = () => page.getByRole('button', { name: 'Open a folder' });
const cells = () => page.locator('.grid .cell');

await browserTab();
await page.evaluate(async () => {
  const f = window.fake;
  const [red, green, blue] = await Promise.all(['red', 'green', 'blue'].map(f.photo));
  await f.make('Holiday', { 'a.jpg': red, 'b.jpg': green, 'c.jpg': blue, 'notes.txt': 'x', '_bin/b.jpg': blue });
});

await check('a cancelled picker changes nothing', async () => {
  await openButton().click();
  await page.waitForTimeout(300);
  assert.deepEqual(await lastCall(), { id: 'rawboy-browse', mode: 'readwrite', startIn: null });
  assert.equal(await cells().count(), 0);
  assert.equal(await page.getByText('Couldn’t open').or(page.getByText("Couldn't open")).count(), 0);
});

await check('opens a folder and makes thumbnails', async () => {
  await pick('Holiday');
  await openButton().click();
  await until(() => cells().count(), 3);
  await until(() => page.locator('.grid .cell img').count(), 3);
});

await check('ratings go into sidecars', async () => {
  await cells().nth(0).click();
  await page.keyboard.press('4');
  await until(() => tree('Holiday'), ['_bin/b.jpg', 'a.jpg', 'a.xmp', 'b.jpg', 'c.jpg', 'notes.txt']);
  assert.match(await text('Holiday', 'a.xmp'), /xmp:Rating="4"/);
  await page.keyboard.press('Escape');
});

await check('rejects move to the bin without overwriting', async () => {
  await cells().nth(1).click();
  await page.keyboard.press('x');
  await page.keyboard.press('Escape');
  await page.getByRole('button', { name: /reject/i }).filter({ hasText: /bin/i }).first().click();
  const confirm = page.locator('.dialog button.primary');
  if (await confirm.count()) await confirm.click();
  await until(() => tree('Holiday'), ['_bin/b-1.jpg', '_bin/b-1.xmp', '_bin/b.jpg', 'a.jpg', 'a.xmp', 'c.jpg', 'notes.txt']);
  await until(() => cells().count(), 2);
});

await check('undo brings them back', async () => {
  await page.getByRole('button', { name: 'Undo' }).click();
  await until(() => tree('Holiday'), ['_bin/b.jpg', 'a.jpg', 'a.xmp', 'b.jpg', 'b.xmp', 'c.jpg', 'notes.txt']);
});

await check('reopens the folder after a reload', async () => {
  await browserTab();
  await page.getByRole('button', { name: 'Reopen Holiday' }).click();
  await until(() => cells().count(), 3);
  assert.equal(await page.evaluate(() => window.fake.calls.length), 0);
});

await check('a refused folder starts the picker in it', async () => {
  await browserTab();
  await page.evaluate(() => {
    FileSystemHandle.prototype.queryPermission = async () => 'prompt';
    FileSystemHandle.prototype.requestPermission = async () => 'denied';
  });
  await page.getByRole('button', { name: 'Reopen Holiday' }).click();
  await until(lastCall, { id: 'rawboy-browse', mode: 'readwrite', startIn: 'Holiday' });
});

await check('an unanswered prompt says so and forgets the folder', async () => {
  await browserTab();
  await page.evaluate(() => {
    FileSystemHandle.prototype.queryPermission = async () => 'prompt';
    FileSystemHandle.prototype.requestPermission = () => new Promise(() => undefined);
  });
  await page.getByRole('button', { name: 'Reopen Holiday' }).click();
  await page.getByText('didn’t show its access prompt for Holiday').waitFor({ timeout: 6000 });
  assert.equal(await page.getByRole('button', { name: 'Reopen Holiday' }).count(), 0);
});

await check('a dropped folder opens', async () => {
  await browserTab();
  await page.evaluate(async () => {
    const dir = await (await navigator.storage.getDirectory()).getDirectoryHandle('Holiday');
    const event = new DragEvent('drop', { bubbles: true, cancelable: true });
    Object.defineProperty(event, 'dataTransfer', { value: { files: [], types: ['Files'], items: [{ kind: 'file', getAsFileSystemHandle: async () => dir }] } });
    document.body.dispatchEvent(event);
  });
  await until(() => cells().count(), 3);
});

await check('a deleted folder is forgotten and the picker opens', async () => {
  await browserTab();
  await page.evaluate(() => window.fake.remove('Holiday'));
  await page.getByRole('button', { name: 'Reopen Holiday' }).click();
  await until(lastCall, { id: 'rawboy-browse', mode: 'readwrite', startIn: null });
  await until(() => page.getByRole('button', { name: 'Reopen Holiday' }).count(), 0);
});

await check('the LUT folder comes back after a reload', async () => {
  await page.evaluate(() => window.fake.make('LUTs', { 'warm.cube': 'x', 'read me.txt': 'x' }));
  const user = () => page.evaluate(async () => {
    const { LutRepository } = await import('/src/engine/lut/LutRepository.ts');
    await LutRepository.rescan();
    return LutRepository.library().user.map((e) => e.name);
  });
  await pick('LUTs');
  await page.evaluate(async () => (await import('/src/engine/lut/LutRepository.ts')).LutRepository.chooseFolder());
  assert.deepEqual(await lastCall(), { id: 'rawboy-luts', mode: 'read', startIn: null });
  assert.deepEqual(await user(), ['warm']);
  await browserTab();
  assert.deepEqual(await user(), ['warm']);
});

await check('exports get free names, in subfolders too', async () => {
  await page.evaluate(() => window.fake.make('Out', { 'a.jpg': 'old' }));
  await pick('Out');
  const names = await page.evaluate(async () => {
    const { localFolder, pickOutputFolder } = await import('/src/ui/common/files.ts');
    const out = localFolder(await pickOutputFolder());
    const nameFor = (k) => (k ? `a-${k}.jpg` : 'a.jpg');
    return [out.name, await out.write(nameFor, new Blob(['new'])), await (await out.child('web')).write(nameFor, new Blob(['web']))];
  });
  assert.deepEqual(names, ['Out', 'a-1.jpg', 'a.jpg']);
  assert.deepEqual(await lastCall(), { id: 'rawboy-export', mode: 'readwrite', startIn: null });
  assert.deepEqual(await tree('Out'), ['a-1.jpg', 'a.jpg', 'web/a.jpg']);
  assert.equal(await text('Out', 'a.jpg'), 'old');
  assert.equal(await text('Out', 'a-1.jpg'), 'new');
});

await check('Auto keeps previews on disk and empties them on the next visit', async () => {
  const [kept, before, after] = await page.evaluate(async () => {
    const { PreviewCache } = await import('/src/ui/auto/PreviewCache.ts');
    const image = { width: 2, height: 1, pixels: new Uint16Array([1, 2, 3, 4, 5, 6]), fullWidth: 20, fullHeight: 10 };
    const cache = new PreviewCache();
    for (let i = 0; i < 8; i++) await cache.put(`${i}`, image);
    const back = await cache.get('0');
    const files = (await window.fake.tree('auto-previews')).length;
    await new PreviewCache().get('0');
    return [[back.fullWidth, ...back.pixels], files, (await window.fake.tree('auto-previews')).length];
  });
  assert.deepEqual(kept, [20, 1, 2, 3, 4, 5, 6]);
  assert.equal(before, 8);
  assert.equal(after, 0);
});

await check('a cancelled video export leaves no file, a finished one stays', async () => {
  const names = await page.evaluate(async () => {
    const { platform } = await import('/src/platform/platform.ts');
    const folder = await platform().pickFolder('video-export-folder', { write: true });
    const write = async (file) => {
      const w = await file.handle.createWritable();
      await w.write('video');
      await w.close();
    };
    await write(await platform().createOutput(folder, 'kept.mp4'));
    await (await platform().createOutput(folder, 'cancelled.mp4')).discard();
    return window.fake.tree('Out');
  });
  assert.deepEqual(names, ['a-1.jpg', 'a.jpg', 'kept.mp4', 'web/a.jpg']);
});

await check('no errors on the page', async () => assert.deepEqual(errors, []));
console.log(`${passed} passed`);
await browser.close();
