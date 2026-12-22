// Pages reach the user's files through platform(), so that the Windows app can put its own in place.
import { readdirSync, readFileSync } from 'node:fs';
import { join, relative } from 'node:path';
import { expect, it } from 'vitest';

const SRC = join(__dirname, '../..');
const DIRECT = /showDirectoryPicker|showSaveFilePicker|getAsFileSystemHandle|FileSystemDirectoryHandle|getDirectoryHandle|getFileHandle|navigator\.storage/;

it('only src/platform uses the browser’s file system directly', () => {
  const files = readdirSync(SRC, { recursive: true, encoding: 'utf8' }).filter((f) => /\.tsx?$/.test(f));
  const direct = files.map((f) => join(SRC, f)).filter((f) => DIRECT.test(readFileSync(f, 'utf8'))).map((f) => relative(SRC, f));
  expect(files.length).toBeGreaterThan(100);
  expect(direct.filter((f) => !/^platform[\\/]/.test(f))).toEqual([]);
});
