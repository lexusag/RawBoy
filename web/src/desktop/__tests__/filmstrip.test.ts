import { beforeEach, describe, expect, it, vi } from 'vitest';
import { MemoryFileHost } from '@rawboy/viewer/host';
import { PathFile } from '../../platform/PathFile';
import { Filmstrip } from '../Filmstrip';

/** What the strip knows of ProStore; a photo is open once its [load] is let go. */
class FakePro {
  file: File | null = null;
  busy = false;
  state = { fileName: null };
  asked: string[] = [];
  messages: string[] = [];
  broken = '';
  hold: Promise<void> | null = null;
  private readonly listeners = new Set<() => void>();
  subscribe = (l: () => void) => {
    this.listeners.add(l);
    return () => this.listeners.delete(l);
  };
  showMessage = (m: string) => void this.messages.push(m);
  async open(file: File) {
    this.asked.push(file.name);
    this.busy = true;
    await this.hold;
    this.busy = false;
    if (file.name !== this.broken) this.file = file;
    for (const l of this.listeners) l();
  }
}

describe('the filmstrip', () => {
  let files: MemoryFileHost;
  let pro: FakePro;
  let strip: Filmstrip;
  let onlineOnly: string[];
  const at = (...names: string[]) => names.reduce((p, n) => files.paths.join(p, n), files.root);
  const open = async (...names: string[]) => {
    await pro.open(await PathFile.open(files, at(...names)));
    await vi.waitFor(() => expect(strip.state.at).not.toBeNull());
  };
  const made: string[] = [];
  const current = () => strip.state.photos.find((p) => p.path === strip.state.at)?.name;

  beforeEach(async () => {
    files = new MemoryFileHost({ windows: true });
    onlineOnly = [];
    for (const path of ['Київ/IMG_10.CR3', 'Київ/IMG_2.CR3', 'Київ/IMG_2.JPG', 'Київ/IMG_2.xmp', 'Київ/IMG_3.dng', 'Київ/.x.dng', 'Alone/a.dng']) {
      const [folder, name] = path.split('/');
      await files.mkdir(at(folder));
      await files.writeFileAtomic(at(folder, name), new Uint8Array(1));
    }
    const list = files.listFolder.bind(files);
    vi.spyOn(files, 'listFolder').mockImplementation(async (p) => (await list(p)).map((e) => ({ ...e, onlineOnly: onlineOnly.includes(e.name) })));
    files.reads.length = 0;
    pro = new FakePro();
    made.length = 0;
    strip = new Filmstrip(pro as never, files, async (f) => {
      made.push(f.name);
      return new Blob(['']);
    });
    strip.follow();
  });

  it('shows the open photo’s folder by name, pairs once, and reads no photo', async () => {
    await open('Київ', 'IMG_2.JPG');
    expect(strip.state.photos.map((p) => p.name)).toEqual(['IMG_2.CR3', 'IMG_3.dng', 'IMG_10.CR3']);
    expect(current()).toBe('IMG_2.CR3');
    await open('Alone', 'a.dng');
    await vi.waitFor(() => expect(current()).toBe('a.dng'));
    expect(strip.state.photos).toHaveLength(1);
    expect(files.reads).toEqual([]);
  });

  it('steps past what is only in the cloud, and stops at the ends', async () => {
    onlineOnly = ['IMG_3.dng'];
    await open('Київ', 'IMG_2.CR3');
    strip.step(-1);
    strip.step(1);
    await vi.waitFor(() => expect(pro.file?.name).toBe('IMG_10.CR3'));
    strip.step(1);
    expect(pro.asked).toEqual(['IMG_2.CR3', 'IMG_10.CR3']);
  });

  it('opens only the last photo asked for while one is loading', async () => {
    await open('Київ', 'IMG_2.CR3');
    let go = () => {};
    pro.hold = new Promise((ok) => (go = ok));
    strip.step(1);
    await vi.waitFor(() => expect(pro.asked).toHaveLength(2));
    strip.step(1);
    strip.step(-1);
    strip.step(1);
    expect(current()).toBe('IMG_10.CR3');
    go();
    await vi.waitFor(() => expect(pro.file?.name).toBe('IMG_10.CR3'));
    expect(pro.asked).toEqual(['IMG_2.CR3', 'IMG_3.dng', 'IMG_10.CR3']);
    expect(current()).toBe('IMG_10.CR3');
  });

  it('goes on past a photo that doesn’t open, and waits for an export', async () => {
    await open('Київ', 'IMG_2.CR3');
    pro.broken = 'IMG_3.dng';
    strip.step(1);
    await vi.waitFor(() => expect(pro.asked).toHaveLength(2));
    await new Promise((ok) => setTimeout(ok));
    strip.step(1);
    await vi.waitFor(() => expect(pro.file?.name).toBe('IMG_10.CR3'));
    await new Promise((ok) => setTimeout(ok));
    pro.busy = true;
    strip.step(-1);
    expect([current(), pro.messages.length]).toEqual(['IMG_10.CR3', 1]);
  });

  it('makes thumbnails of what is in view only, and none of what is in the cloud', async () => {
    onlineOnly = ['IMG_3.dng'];
    await open('Київ', 'IMG_2.CR3');
    const [first, cloud, last] = strip.state.photos.map((p) => p.path);
    strip.inView(cloud, true);
    strip.inView(first, true);
    await vi.waitFor(() => expect(strip.thumbnail(first)).toMatch(/^blob:/));
    strip.inView(first, true);
    expect(made).toEqual(['IMG_2.CR3']);
    expect(strip.thumbnail(last)).toBeUndefined();
  });

  it('sees photos that came and went', async () => {
    await open('Київ', 'IMG_2.CR3');
    await files.writeFileAtomic(at('Київ', 'IMG_4.CR3'), new Uint8Array(1));
    await files.recycle([at('Київ', 'IMG_3.dng')]);
    await strip.reload();
    expect(strip.state.photos.map((p) => p.name)).toEqual(['IMG_2.CR3', 'IMG_4.CR3', 'IMG_10.CR3']);
    expect(current()).toBe('IMG_2.CR3');
  });
  it('picks photos for an export without opening them, and never one in the cloud by the way', async () => {
    onlineOnly = ['IMG_3.dng'];
    await open('Київ', 'IMG_2.CR3');
    const [first, cloud, last] = strip.state.photos.map((p) => p.path);
    strip.click(last, 'shift');
    expect(strip.batch).toEqual([first, last]);
    strip.click(cloud, 'ctrl');
    expect(strip.batch).toEqual([first, cloud, last]);
    strip.pickAll();
    expect(strip.batch).toEqual([first, last]);
    expect(pro.asked).toEqual(['IMG_2.CR3']);
    strip.click(last, 'plain');
    expect(strip.batch).toEqual([]);
    await vi.waitFor(() => expect(current()).toBe('IMG_10.CR3'));
  });
});
