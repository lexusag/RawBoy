// The licences of the Rust crates in RawBoy Desktop for Windows, as one text for its Licences window:
//   node windows/tools/rust-notices.mjs <cargo target> <file to write>
// The installer's build runs it, so the list is always that build's. It ends with 1 when a crate has no licence text to show.
import { execFileSync } from 'node:child_process';
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';

const [target, out] = process.argv.slice(2);
if (!target || !out) {
  console.error('Usage: node rust-notices.mjs <cargo target> <file to write>');
  process.exit(2);
}
const metadata = JSON.parse(execFileSync('cargo', ['metadata', '--locked', '--format-version', '1', '--filter-platform', target], {
  cwd: join(import.meta.dirname, '../src-tauri'), encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'inherit'],
}));

const LINE = '='.repeat(80);
const LICENCE_FILE = /^(licen[cs]e|copying|unlicense|notice)/i;
/** RawBoy's own crates; the Viewer's are MIT, and RawBoy's too. */
const OWN = /^rawboy-/;

/** The crates that end up in the app: what the app's crate needs when it runs, not what builds or tests it. */
function shipped() {
  const nodes = new Map(metadata.resolve.nodes.map((n) => [n.id, n]));
  const found = new Set();
  const waiting = [metadata.resolve.root];
  while (waiting.length) {
    const id = waiting.pop();
    if (found.has(id)) continue;
    found.add(id);
    waiting.push(...nodes.get(id).deps.filter((d) => d.dep_kinds.some((k) => k.kind === null)).map((d) => d.pkg));
  }
  return metadata.packages.filter((p) => found.has(p.id) && !OWN.test(p.name)).sort((a, b) => a.name.localeCompare(b.name, 'en') || a.version.localeCompare(b.version, 'en'));
}

/** The licence texts beside the crate. Of a choice that has MIT only the MIT one: the others don't apply then. */
function textsOf(crate) {
  const folder = dirname(crate.manifest_path);
  const files = readdirSync(folder, { withFileTypes: true }).filter((f) => f.isFile() && LICENCE_FILE.test(f.name) && !f.name.endsWith('.spdx')).map((f) => f.name).sort();
  const mit = /\bMIT\b/.test(crate.license) && !/\bAND\b/.test(crate.license) ? files.filter((f) => /mit/i.test(f)) : [];
  return (mit.length ? mit : files).map((f) => readFileSync(join(folder, f), 'utf8').replace(/\r\n?/g, '\n').trim());
}

const crates = shipped();
const own = new Map(crates.map((c) => [c, textsOf(c)]));
/** Some crates come without the text: another one of the same repository or, for a licence that names nobody, of the same licence has it. */
function borrowed(crate) {
  const withText = crates.filter((c) => own.get(c).length > 0 && c.license === crate.license);
  const sibling = withText.find((c) => c.repository && c.repository === crate.repository) ?? (crate.license === 'MPL-2.0' && withText[0]);
  if (sibling) return own.get(sibling);
  return crate.license === 'MIT' ? [mitOf(crate)] : [];
}
const mitOf = (crate) => `MIT License

Copyright (c) ${crate.authors.map((a) => a.replace(/ <.*>/, '')).join(', ') || `the authors of ${crate.name} (${crate.repository})`}

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.`;

// Each text once, with all the crates it is for.
const byText = new Map();
const without = [];
for (const crate of crates) {
  const texts = own.get(crate).length ? own.get(crate) : borrowed(crate);
  if (!crate.license || texts.length === 0) without.push(`${crate.name} ${crate.version} (${crate.license})`);
  for (const text of texts) {
    const same = text.replace(/\s+/g, ' ');
    if (!byText.has(same)) byText.set(same, { text, crates: [] });
    byText.get(same).crates.push(crate);
  }
}
if (without.length) {
  console.error(`No licence text for ${without.join(', ')}: say in ${import.meta.filename} where it is.`);
  process.exit(1);
}

writeFileSync(out, `${LINE}
Rust crates in RawBoy Desktop for Windows
${LINE}

Unmodified. The source of each is at https://crates.io/crates/<name>/<version>.

${crates.map((c) => `${c.name} ${c.version}: ${c.license}`).join('\n')}

${[...byText.values()].map(({ text, crates }) => `${LINE}\n${crates.map((c) => `${c.name} ${c.version}`).join(', ')}\n${LINE}\n\n${text}\n`).join('\n')}`);
console.log(`${crates.length} crates, ${byText.size} texts`);
