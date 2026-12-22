import { expect, test } from 'vitest';
import { MemoryFileHost, type FileHost } from '@rawboy/viewer/host';

test('the Viewer package is installed and works', async () => {
  const host: FileHost = new MemoryFileHost();
  await host.writeFileAtomic('/IMG_1.xmp', new TextEncoder().encode('x'));
  expect((await host.listFolder('/')).map((e) => e.name)).toEqual(['IMG_1.xmp']);
});
