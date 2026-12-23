import { MemoryFileHost } from '@rawboy/viewer/host';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { DEFAULT_PARAMS, type DevelopParams } from '../../engine/develop/DevelopParams';
import { DEFAULT_EXPORT } from '../../engine/export/ExportSettings';
import { DesktopPlatform } from '../../platform/DesktopPlatform';
import { PathFile } from '../../platform/PathFile';
import { setPlatform } from '../../platform/platform';
import { ProBatchExport, type ExportPhoto } from '../ProBatchExport';

let files = new MemoryFileHost({ windows: true });
const at = (...names: string[]) => names.reduce((p, n) => files.paths.join(p, n), files.root);
let platform = new DesktopPlatform(files, {} as never);
const picked = ['1.dng', '2.dng', '3.dng'].map((n) => at('Shoot', n));

let written: { name: string; exposure: number; frame: number | undefined }[];
let messages: string[];
let kept: DevelopParams[];
let pro: { file: File | null; onScreen: DevelopParams };
let broken: string;
let during: (batch: ProBatchExport, name: string) => void;

const params = (exposure: number): DevelopParams => ({ ...DEFAULT_PARAMS, exposure });

function make() {
  const develop: ExportPhoto = async (file, edits, settings, folder, onProgress) => {
    during(batch, file.name);
    if (file.name === broken) throw new Error('not a photo');
    onProgress(0.5);
    const { exposure } = edits(DEFAULT_PARAMS, 1);
    await folder.write((c) => file.name.replace('.dng', `-rawboy${c || ''}.jpg`), new Blob(['x']));
    written.push({ name: file.name, exposure, frame: settings.frameNumber });
  };
  const store = {
    get file() {
      return pro.file;
    },
    // The sidecar of N.dng says N EV.
    editsOf: async (file: File, open: boolean) => () => (open ? pro.onScreen : params(parseInt(file.name, 10))),
    keptByExport: (p: DevelopParams) => void kept.push(p),
    showMessage: (m: string) => void messages.push(m),
  };
  const batch = new ProBatchExport(store as never, { batch: picked, subscribe: () => () => {} } as never, platform, develop);
  return batch;
}

beforeEach(async () => {
  files = new MemoryFileHost({ windows: true });
  platform = new DesktopPlatform(files, {} as never);
  setPlatform(platform);
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => {} });
  for (const folder of ['Shoot', 'Out']) await files.mkdir(at(folder));
  for (const p of picked) await files.writeFileAtomic(p, new Uint8Array(1));
  [written, messages, kept, broken, during] = [[], [], [], '', () => {}];
  pro = { file: null, onScreen: params(-1) };
});
afterEach(() => {
  setPlatform(null);
  vi.unstubAllGlobals();
});

const names = async (folder: string) => (await files.listFolder(at(...folder.split('/')))).map((e) => e.name);

it('exports each photo with its own edits, the open one as it is on screen', async () => {
  pro.file = await PathFile.open(files, picked[1]);
  await make().run(DEFAULT_EXPORT, platform.folder(at('Out')), '');
  expect(written).toEqual([
    { name: '1.dng', exposure: 1, frame: 1 }, { name: '2.dng', exposure: -1, frame: 2 }, { name: '3.dng', exposure: 3, frame: 3 },
  ]);
  expect(kept).toEqual([pro.onScreen]);
  expect(await names('Out')).toEqual(expect.arrayContaining(['1-rawboy.jpg', '2-rawboy.jpg', '3-rawboy.jpg']));
  expect(messages).toEqual(['Saved 3 photos to Out']);
});

it('saves beside each photo, in a subfolder when one is named', async () => {
  await make().run(DEFAULT_EXPORT, null, 'web');
  expect(await names('Shoot/web')).toHaveLength(3);
  expect(messages).toEqual(['Saved 3 photos to each photo’s folder › web']);
});

it('goes on after a failure, and says which it was', async () => {
  broken = '1.dng';
  await make().run(DEFAULT_EXPORT, null, '');
  expect(written.map((w) => w.name)).toEqual(['2.dng', '3.dng']);
  expect(messages).toEqual(['Saved 2 photos to each photo’s folder · 1 failed (1.dng: not a photo)']);
});

it('stops after the photo being exported', async () => {
  during = (batch, name) => {
    expect(batch.exporting).toBe(true);
    if (name === '2.dng') batch.stop();
  };
  const batch = make();
  await batch.run(DEFAULT_EXPORT, null, '');
  expect(written.map((w) => w.name)).toEqual(['1.dng', '2.dng']);
  expect(messages[0]).toMatch(/^Stopped · Saved 2 photos/);
  expect(batch.exporting).toBe(false);
});
