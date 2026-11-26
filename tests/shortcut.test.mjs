// shortcut.sh checks: node --test tests/
// Runs the real script on a temporary bindings.lua, with a stand-in hyprctl
// that reports a fixed set of bindings and config errors.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawnSync } from 'node:child_process'

const script = new URL('../shortcut.sh', import.meta.url).pathname
const id = 'io.github.carlthegreatt.omanotes'
const ours = `o.bind("SUPER + Z", "Notes", "omarchy-shell shell toggle ${id} '{}'")`
const binds = [
  { modmask: 64, key: 'Z', description: 'Notes', dispatcher: '__lua' },
  { modmask: 64, key: 'C', description: 'Universal copy', dispatcher: '__lua' },
  { modmask: 64, key: 'Return', description: '', dispatcher: 'exec' },
]

function setup(config, { breakOnReload = false } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'omanotes-key-'))
  fs.writeFileSync(path.join(dir, 'binds.json'), JSON.stringify(binds))
  fs.writeFileSync(path.join(dir, 'hyprctl'), `#!/bin/sh
case "$1" in
  binds) cat "${dir}/binds.json" ;;
  configerrors) cat "${dir}/errors" 2>/dev/null ;;
  reload) ${breakOnReload ? `echo "bindings.lua:1: bad" > "${dir}/errors"` : ':'} ;;
esac
`, { mode: 0o755 })
  const file = path.join(dir, 'bindings.lua')
  fs.writeFileSync(file, config)
  const run = (combo, mask, key) => spawnSync('sh', [script, file, id, combo, String(mask), key],
    { env: { ...process.env, PATH: `${dir}:${process.env.PATH}` }, encoding: 'utf8' })
  return { dir, file, run, read: () => fs.readFileSync(file, 'utf8') }
}

test('a free combination replaces only the Omanotes line, with a backup', () => {
  const before = `-- top\n${ours}\no.bind("SUPER + C", "Universal copy", "x")\n-- o.bind("SUPER + Z", "old", "omarchy-shell shell toggle ${id} '{}'")\n`
  const t = setup(before)
  const r = t.run('CTRL + ALT + N', 12, 'N')
  assert.equal(r.status, 0, r.stderr)
  assert.equal(t.read(), before.replace('o.bind("SUPER + Z", "Notes"', 'o.bind("CTRL + ALT + N", "Notes"'))
  assert.equal(fs.readFileSync(r.stdout.trim(), 'utf8'), before) // the backup it names
})

test('a taken combination is refused and names its owner; a lowercase key still matches', () => {
  const t = setup(ours + '\n')
  let r = t.run('SUPER + C', 64, 'C')
  assert.equal(r.status, 3)
  assert.equal(r.stdout.trim(), 'Universal copy')
  r = t.run('SUPER + RETURN', 64, 'RETURN')
  assert.equal(r.status, 3)
  assert.equal(r.stdout.trim(), 'exec') // no description: the dispatcher
  assert.equal(t.read(), ours + '\n')
  assert.equal(fs.readdirSync(t.dir).filter((f) => f.includes('.bak.')).length, 0)
})

test('our own current key is not reported as taken', () => {
  const t = setup(ours + '\n')
  assert.equal(t.run('SUPER + Z', 64, 'Z').status, 0)
})

test('no Omanotes line (only a commented one): the binding is added', () => {
  const t = setup(`-- ${ours}\n`)
  assert.equal(t.run('SUPER + F9', 64, 'F9').status, 0)
  assert.ok(t.read().endsWith(`-- Omanotes\no.bind("SUPER + F9", "Notes", "omarchy-shell shell toggle ${id} '{}'")\n`))
})

test('a new config error puts the file back', () => {
  const t = setup(ours + '\n', { breakOnReload: true })
  const r = t.run('CTRL + ALT + N', 12, 'N')
  assert.equal(r.status, 2)
  assert.match(r.stdout, /bad/)
  assert.equal(t.read(), ours + '\n')
})

test('a missing bindings file is reported', () => {
  const t = setup('')
  const r = spawnSync('sh', [script, path.join(t.dir, 'nope.lua'), id, 'SUPER + N', '64', 'N'], { encoding: 'utf8' })
  assert.equal(r.status, 4)
})
