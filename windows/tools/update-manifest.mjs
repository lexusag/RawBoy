// The file the app asks about updates (`plugins.updater.endpoints` in windows-installer.yml), from a folder of signed installers:
//
//   node windows/tools/update-manifest.mjs v1.40.0 folder > latest.json
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

const [tag, folder] = process.argv.slice(2);
const platforms = {};
for (const [platform, arch] of [['windows-x86_64', 'x64'], ['windows-aarch64', 'arm64']]) {
  const name = `RawBoy-Desktop-${tag}-${arch}-setup.exe`;
  if (!existsSync(join(folder, name))) throw new Error(`${name} is missing`);
  platforms[platform] = {
    signature: readFileSync(join(folder, `${name}.sig`), 'utf8').trim(),
    url: `https://github.com/lexusag/RawBoy/releases/download/${tag}/${name}`,
  };
}
console.log(JSON.stringify({ version: tag.replace(/^v/, ''), pub_date: new Date().toISOString(), platforms }, null, 2));
