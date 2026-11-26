// Logic checks: node --test tests/
// canvas.js and names.js run as they are; the canvas state functions are
// lifted out of Notes.qml and run with small stubs.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'

const read = (f) => fs.readFileSync(new URL('../' + f, import.meta.url), 'utf8')

// A QML JavaScript library (".pragma library") as a plain object of its functions.
function library(file) {
  const src = read(file).replace(/^\.pragma library\s*$/m, '')
  const names = [...src.matchAll(/^function (\w+)/gm)].map((m) => m[1])
  return new Function(src + '\nreturn {' + names.join(',') + '}')()
}
const Ink = library('canvas.js')
const Names = library('names.js')
const colors = { ink: '#eeeeee', accent: '#77aa99', bg: '#111111' }

function pad() {
  const src = read('Notes.qml')
  let block = src.slice(src.indexOf('  // ---- Drawing ----'), src.indexOf('  Component.onCompleted: {\n    var sample'))
  block = block.replace(/^  (?:readonly )?property (?:var|string|int|bool|real) (\w+): (.*)$/gm, 'var $1 = $2')
  // QML objects (Timer { … }, Process { … }) at the section's top level aren't JavaScript: drop them.
  block = block.replace(/^  [A-Z]\w* \{[\s\S]*?^  \}$/gm, '')
  const stubs = `
    var Color = { accent: "${colors.accent}" }, root = { fgColor: "${colors.ink}", bgColor: "${colors.bg}" }
    var tabs = [{ file: "Canvas.svg", text: "", dirty: false }], current = 0, confirmCloseIndex = -1
    function scheduleSave() {}
    function isDraw() { return true }
    var live = { requestPaint() {} }, pad = { width: 400, height: 300, forceActiveFocus() {} }
    var snapTimer = { restart() {}, stop() {} }, padMouse = { pressed: false }, textInput = { text: '' }`
  return new Function('Ink', stubs + block + `
    return { get strokes() { return strokes }, get undo() { return undoStack }, get redo() { return redoStack },
      get sel() { return selectedImage }, get view() { return [viewScale, panX, panY] }, tabs,
      set: setStrokes, tool(t) { drawTool = t },
      penDown, penMove, penUp, undoDraw, redoDraw, clearDrawing, svgText, parseSvg,
      zoomAt, resetView, handDown, handMove, handUp, deleteSelectedImage }`)(Ink)
}

test('strokes: draw, dot, save and reload', () => {
  const c = pad()
  c.penDown(10, 10); c.penMove(20, 20); c.penMove(20.5, 20.2); c.penMove(30, 25); c.penUp()
  assert.deepEqual(c.strokes[0].pts, [10, 10, 20, 20, 30, 25]) // the tiny move is skipped; simplified on release
  c.penDown(100, 100); c.penUp()
  assert.equal(c.strokes.length, 2)
  assert.deepEqual(c.parseSvg(c.tabs[0].text), c.strokes)
  const far = [{ c: '#61afef', w: 4, pts: [-50, -20, 2, 2] }]
  assert.deepEqual(Ink.parseSvg(Ink.svgText(far, colors)), far)
  assert.match(Ink.svgText(far, colors), /viewBox="-62 -32 /)
})

test('pen pressure is kept per point and survives a reload', () => {
  const c = pad()
  c.penDown(0, 0, 0.2); c.penMove(10, 0, 0.5); c.penMove(20, 0, 0.9); c.penUp()
  assert.deepEqual(c.strokes[0].pr, [0.2, 0.2, 0.5, 0.9])
  assert.deepEqual(Ink.parseSvg(c.tabs[0].text), c.strokes)
  assert.equal(Ink.parseSvg('<polyline class="ink" stroke="#fff" stroke-width="3" points="0,0 1,1" data-pressure="0.5"/>')[0].pr, undefined) // count mismatch: dropped
  c.penDown(0, 0); c.penUp()
  assert.equal(c.strokes[1].pr, undefined) // a mouse stroke has none
})

test('eraser, undo, redo, clear', () => {
  const c = pad()
  c.penDown(10, 10); c.penMove(30, 30); c.penUp()
  c.penDown(100, 100); c.penUp()
  c.tool('eraser'); c.penDown(0, 0); c.penMove(99, 101); c.penUp()
  assert.equal(c.strokes.length, 1)
  c.undoDraw(); assert.equal(c.strokes.length, 2)
  c.redoDraw(); assert.equal(c.strokes.length, 1)
  c.clearDrawing(); assert.equal(c.tabs[0].text, '')
  c.undoDraw(); assert.equal(c.strokes.length, 1)
})

test('zoom keeps the pointed spot still; a saved view is checked', () => {
  const c = pad()
  c.zoomAt(100, 50, 2); assert.deepEqual(c.view, [2, -100, -50])
  c.zoomAt(0, 0, 100); assert.equal(c.view[0], 4)
  c.resetView(); assert.deepEqual(c.view, [1, 0, 0])
  assert.deepEqual(Ink.sanitizeView({ s: 9, x: 5, y: 'a' }, 0.25, 4), { s: 1, x: 0, y: 0 })
  assert.deepEqual(Ink.sanitizeView({ s: 9, x: 5, y: -3 }, 0.25, 4), { s: 4, x: 5, y: -3 })
  assert.deepEqual(Ink.sanitizeView(null, 0.25, 4), { s: 1, x: 0, y: 0 })
})

test('pictures: save, eraser, move, resize, delete', () => {
  const c = pad()
  c.set([{ img: 'images/p.png', x: 10, y: 10, w: 100, h: 50 }, { c: 'ink', w: 2, pts: [20, 20, 30, 30] }])
  assert.deepEqual(c.parseSvg(c.svgText(c.strokes)), c.strokes)
  assert.equal(Ink.parseSvg('<image href="../../.ssh/id" x="0" y="0" width="5" height="5"/>').length, 0)

  c.tool('eraser'); c.penDown(50, 30); c.penMove(25, 25); c.penUp()
  assert.equal(c.strokes.length, 1)
  assert.ok(c.strokes[0].img) // the eraser leaves the picture

  assert.ok(c.handDown(50, 30)); c.handMove(60, 45); c.handUp()
  assert.deepEqual([c.strokes[0].x, c.strokes[0].y, c.strokes[0].w], [20, 25, 100])

  const before = c.undo.length
  assert.ok(c.handDown(120, 75)); c.handMove(170, 75); c.handUp() // bottom-right corner
  assert.deepEqual([c.strokes[0].w, c.strokes[0].h], [150, 75])
  assert.equal(c.undo.length, before + 1)

  assert.ok(!c.handDown(500, 500)); assert.equal(c.sel, -1)
  c.handDown(50, 50); c.deleteSelectedImage()
  assert.equal(c.strokes.length, 0)
  c.undoDraw(); assert.equal(c.strokes.length, 1)
  assert.deepEqual(Ink.placeImage(1000, 500, 400, 300, { s: 2, x: 0, y: 0 }), { x: 40, y: 45, w: 120, h: 60 })
})

test('names: first line, file name, unique name', () => {
  assert.equal(Names.markdownFirstLine('&nbsp;\n\n**Hello** _world_\n'), 'Hello world')
  assert.equal(Names.markdownFirstLine('snake\\_case \\*not italic\\*'), 'snake_case *not italic*')
  assert.equal(Names.baseName('a/b:c', 'Untitled'), 'abc')
  assert.equal(Names.baseName('   ', 'Untitled'), 'Untitled')
  assert.equal(Names.baseName('one two three four five six seven eight', 'U'), 'one two three four five six')
  assert.equal(Names.uniqueName('Note', -1, [{ file: 'note.md' }, { file: 'Note 2.md' }]), 'Note 3.md')
  assert.equal(Names.uniqueName('Canvas', -1, [{ file: 'Canvas.md' }], '.svg'), 'Canvas.svg')
})

test('typed _ ~ * are escaped, real formatting is not', () => {
  const html = '<html><head><style>p { x: 1 }</style></head><body style="a_b"><p>x _d_ y <span style="font-style:italic">*it*</span></p></body></html>'
  const safe = Names.protectLiterals(html)
  assert.ok(safe.includes('style="a_b"')) // attributes untouched
  assert.ok(!/[_*]/.test(safe.replace(/<[^>]*>/g, ''))) // no literal _ or * left in the text
  assert.equal(Names.restoreLiterals('x \ue000d\ue000 *\ue002it\ue002* \ue001'), 'x \\_d\\_ *\\*it\\** \\~')
})

test('notes load pictures only from their folder; Ctrl+click opens only web links', () => {
  const html = '<p><img src="images/a.png" alt="image" /><img src="https://example.invalid/t.png" />'
    + '<img src="file:///etc/x.png" /><img src="/tmp/x.png" /><img src="../../.ssh/id" /><img src="images/%2e%2e/x.png" /><img src="data:image/png;base64,AA" /></p>'
  assert.equal(Names.localImagesOnly(html), '<p><img src="images/a.png" alt="image" /></p>')
  assert.ok(Names.isOpenableLink('https://omarchy.org'))
  assert.ok(Names.isOpenableLink('mailto:a@b.c'))
  for (const bad of ['file:///etc/passwd', 'javascript:x', '/usr/bin/x', 'steam://run/1']) assert.ok(!Names.isOpenableLink(bad), bad)
})

test('find: every match, ignoring case, query taken literally', () => {
  assert.deepEqual(Names.findAll('Aa aA aa', 'aa'), [0, 3, 6])
  assert.deepEqual(Names.findAll('a.b axb a.b', 'a.b'), [0, 8])           // the dot is not a wildcard
  assert.deepEqual(Names.findAll('(x) [y] $z', '[y]'), [4])
  assert.deepEqual(Names.findAll('aaa', 'aa'), [0])                      // no overlaps
  assert.deepEqual(Names.findAll('abc', ''), [])
  assert.deepEqual(Names.findAll('Straße STRASSE', 'straße'), [0])       // same length as typed
})

test('captured or old plain text stays literal: entities, indentation', () => {
  assert.equal(Names.plainToMarkdown('x &copy; <b>'), 'x \\&copy; \\<b\\>\n')
  assert.equal(Names.plainToMarkdown('    code-like'), '&nbsp;&nbsp;&nbsp;&nbsp;code\\-like\n')
  assert.equal(Names.plainToMarkdown('a\n\nb'), 'a\n\n&nbsp;\n\nb\n')
})

// A hand-drawn-ish path: points along f(t), t in [0, 1], with a little wobble.
const wobbly = (f, n = 60, amp = 1.5) => Array.from({ length: n + 1 }, (_, i) => {
  const [x, y] = f(i / n)
  return [x + amp * Math.sin(i * 1.7), y + amp * Math.cos(i * 2.3)]
}).flat()

test('shape snapping: line, rectangle and ellipse snap; a scribble does not', () => {
  const line = Ink.recognize(wobbly((t) => [10 + 200 * t, 20 + 80 * t]))
  assert.equal(line.length, 4)
  const circle = Ink.recognize(wobbly((t) => [100 + 60 * Math.cos(2 * Math.PI * t), 100 + 40 * Math.sin(2 * Math.PI * t)]))
  assert.equal(circle.length, 98)                                           // 49 points round the ellipse
  const side = (t) => { const k = Math.min(Math.floor(t * 4), 3), p = t * 4 - k; return [[p, 0], [1, p], [1 - p, 1], [0, 1 - p]][k] }
  const box = Ink.recognize(wobbly((t) => { const [u, v] = side(t); return [20 + 150 * u, 30 + 90 * v] }, 80))
  assert.equal(box.length, 10)                                              // 4 corners and back
  const scribble = Ink.recognize(wobbly((t) => [50 + 80 * t + 30 * Math.sin(t * 25), 50 + 60 * Math.sin(t * 9)]))
  assert.equal(scribble, null)
  assert.equal(Ink.recognize([0, 0, 1, 1, 2, 2]), null)                    // too short to guess
})

test('simplify keeps the shape with fewer points, pressure follows', () => {
  const pts = [], pr = []
  for (let i = 0; i <= 100; i++) { pts.push(i, i < 50 ? 0 : i - 50); pr.push(i / 100) }
  const r = Ink.simplify(pts, pr, 0.5)
  assert.deepEqual(r.pts, [0, 0, 50, 0, 100, 50])
  assert.deepEqual(r.pr, [0, 0.5, 1])
  assert.deepEqual(Ink.simplify([1, 1, 1, 1], undefined, 0.5).pts, [1, 1, 1, 1])
})

test('text boxes and highlighter strokes save and reload; bounds and fit', () => {
  const list = [
    { txt: 'Hello <b> & "you"', x: 10, y: 20, size: 20, c: 'accent' },
    { c: 'ink', w: 18, pts: [0, 0, 50, 50], hl: true },
    { c: '#61afef', w: 3, pts: [100, 100, 120, 130] },
  ]
  const back = Ink.parseSvg(Ink.svgText(list, colors))
  assert.deepEqual(back, list)
  assert.match(Ink.svgText(list, colors), /&lt;b&gt; &amp; &quot;you&quot;/)  // escaped in the file
  const b = Ink.bounds(list)
  assert.deepEqual([b.x, b.y], [-9, -9])
  const v = Ink.fitView(b, 400, 300, 0.25, 4)
  assert.ok(v.s > 0 && v.s <= 4)
  assert.equal(Ink.bounds([]), null)
  // the eraser removes a text box it touches, the hand tool moves and resizes it
  assert.equal(Ink.erase(list, 15, 25, 1).length, 2)
  const hit = Ink.hitImage(list, 15, 25, 1)
  assert.deepEqual(hit, { i: 0, mode: 'move' })
  assert.equal(Ink.dragImage(list[0], 'resize', Ink.itemBox(list[0]).w, 0).size, 40)
})

test('reminders: times and durations in a line', () => {
  const now = new Date(2026, 10, 27, 14, 0, 0)
  assert.deepEqual(Names.parseReminder('call dentist @15:00', now).minutes, 60)
  assert.equal(Names.parseReminder('call dentist @15:00', now).message, 'call dentist')
  assert.equal(Names.parseReminder('standup @9am', now).minutes, 19 * 60)        // tomorrow
  assert.equal(Names.parseReminder('tea @2:30pm', now).minutes, 30)
  assert.equal(Names.parseReminder('check oven in 25m', now).minutes, 25)
  assert.equal(Names.parseReminder('check oven in 25m', now).message, 'check oven')
  assert.equal(Names.parseReminder('in 1h30m stretch', now).minutes, 90)
  assert.equal(Names.parseReminder('⏰ in 2h', now).message, 'Reminder')
  assert.equal(Names.parseReminder('room @3 is free', now), null)                // too vague
  assert.equal(Names.parseReminder('email me@work.com', now), null)
  assert.equal(Names.parseReminder('nothing here', now), null)
  assert.equal(Names.parseReminder('@25:00', now), null)
})

test('links between notes survive a save', () => {
  assert.equal(Names.wikiToLinks('see [[Plans 2]] now'), 'see [Plans 2](note:Plans%202) now')
  assert.equal(Names.linksToWiki('see [Plans 2](note:Plans%202) now'), 'see [[Plans 2]] now')
  assert.equal(Names.linksToWiki('typed \\[\\[My\\_note\\]\\] here'), 'typed [[My_note]] here')
  assert.equal(Names.wikiToLinks('escaped \\[[x]]'), 'escaped \\[[x]]')
  assert.equal(Names.markdownFirstLine('[[Plans]]'), 'Plans')
})

test('checklists toggle and convert', () => {
  assert.equal(Names.toggleChecklist('milk'), '- [ ] milk')
  assert.equal(Names.toggleChecklist('- [ ] milk'), '- [x] milk')
  assert.equal(Names.toggleChecklist('- [x] milk'), '- [ ] milk')
  assert.equal(Names.toggleChecklist('- milk'), '- [ ] milk')
  assert.equal(Names.toggleChecklist('&nbsp;'), '- [ ] ')
})

test('#tags match whole tags', () => {
  assert.ok(Names.tagMatches('notes for #work today', '#work'))
  assert.ok(!Names.tagMatches('the #workshop', '#work'))
  assert.ok(Names.tagMatches('#Work', 'work'))
})

test('typed [[links]] come back whatever the writer escaped', () => {
  assert.equal(Names.linksToWiki('see \\[[Plans]] and *it*'), 'see [[Plans]] and *it*')
  assert.equal(Names.linksToWiki('[[Plain]]'), '[[Plain]]')
})

test('translations: every language has every key, with the same placeholders', () => {
  const dir = new URL('../i18n/', import.meta.url)
  const en = JSON.parse(fs.readFileSync(new URL('en.json', dir), 'utf8'))
  const holders = (v) => JSON.stringify(v).match(/%\d/g)?.sort().join() ?? ''
  for (const file of fs.readdirSync(dir).filter((f) => f.endsWith('.json') && f !== 'en.json')) {
    const tr = JSON.parse(fs.readFileSync(new URL(file, dir), 'utf8'))
    assert.deepEqual(Object.keys(tr).sort(), Object.keys(en).sort(), file + ': same keys as en.json')
    for (const k of Object.keys(en)) {
      assert.equal(typeof tr[k], typeof en[k], `${file} ${k}: same kind (text or plural)`)
      if (typeof en[k] === 'object') assert.ok(tr[k].other, `${file} ${k}: has "other"`)
      assert.equal(holders(typeof tr[k] === 'object' ? tr[k].other : tr[k]), holders(typeof en[k] === 'object' ? en[k].other : en[k]), `${file} ${k}: placeholders`)
    }
  }
})

test('links with brackets in the name survive a save', () => {
  const md = 'see [[Fix (bug)]] now'
  assert.equal(Names.linksToWiki(Names.wikiToLinks(md)), md)
})
