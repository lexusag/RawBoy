#!/usr/bin/env node
// Checks RawBoy Camera for iPhone's Ukrainian table against the code (run from anywhere):
//   node tools/ios_camera_strings/check.mjs
// - every static `tr("…")` key (and every Help text) in ios/Camera has a Ukrainian line,
// - every line keeps its `%s` placeholders, and no line is empty,
// - the keys the Android table shares with iOS read the same in both.
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..')

function walk(dir) {
  return readdirSync(dir).flatMap((n) => {
    const p = join(dir, n)
    return statSync(p).isDirectory() ? walk(p) : p.endsWith('.swift') ? [p] : []
  })
}

const lit = '"((?:[^"\\\\]|\\\\.)*)"'
const unescape = (s) => s.replace(/\\(["\\])/g, '$1')

function keysOfSources() {
  const keys = new Set()
  const trRe = new RegExp(`\\btr\\(\\s*${lit}((?:\\s*\\+\\s*${lit})*)`, 'g')
  const helpRe = new RegExp(`HelpSection\\(${lit}|HelpItem\\(${lit},\\s*${lit}\\)`, 'g')
  for (const f of walk(join(root, 'ios', 'Camera'))) {
    if (f.includes('/i18n/')) continue
    const src = readFileSync(f, 'utf8')
    for (const m of src.matchAll(trRe)) {
      let k = m[1]
      for (const x of m[2].matchAll(new RegExp(`\\+\\s*${lit}`, 'g'))) k += x[1]
      keys.add(unescape(k))
    }
    // Settings rows: row("Title", "hint", …) and slider("Title", …) translate their text inside the helper.
    for (const m of src.matchAll(/\b(?:row|slider)\(([^{]*?)(?:Binding\(|value:|\{)/gs)) {
      for (const x of m[1].matchAll(new RegExp(lit, 'g'))) if (/[A-Za-z]{2}/.test(x[1]) && !x[1].includes('\\(')) keys.add(unescape(x[1]))
    }
    if (f.endsWith('Help.swift')) {
      for (const m of src.matchAll(helpRe)) for (const g of m.slice(1)) if (g) keys.add(unescape(g))
    }
  }
  return keys
}

function table(path, re) {
  const out = new Map()
  for (const m of readFileSync(path, 'utf8').matchAll(re)) out.set(unescape(m[1]), unescape(m[2]))
  return out
}

const ios = table(join(root, 'ios/Camera/i18n/StringsUk.swift'), new RegExp(`^    ${lit}:\\n\\s+${lit},`, 'gm'))
const android = table(
  join(root, 'app-camera/src/main/java/app/rawboy/camera/i18n/StringsUk.kt'),
  new RegExp(`^    ${lit} to\\n\\s+${lit},`, 'gm'),
)
const count = (s) => (s.match(/%s/g) ?? []).length
let bad = 0
const fail = (msg) => {
  console.log(msg)
  bad++
}

for (const k of keysOfSources()) if (!ios.has(k)) fail(`missing Ukrainian line: ${JSON.stringify(k.slice(0, 80))}`)
for (const [k, v] of ios) {
  if (!v.trim()) fail(`empty line: ${JSON.stringify(k.slice(0, 80))}`)
  if (count(k) !== count(v)) fail(`placeholders differ: ${JSON.stringify(k.slice(0, 80))}`)
  if (android.has(k) && android.get(k) !== v) fail(`differs from Android's line: ${JSON.stringify(k.slice(0, 80))}`)
}
console.log(`${keysOfSources().size} keys in code; ${ios.size} Ukrainian lines, ${bad} problem${bad === 1 ? '' : 's'}`)
process.exit(bad ? 1 : 0)
