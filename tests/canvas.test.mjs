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
  const stubs = `
    var Color = { accent: "${colors.accent}" }, root = { fgColor: "${colors.ink}", bgColor: "${colors.bg}" }
    var tabs = [{ file: "Canvas.svg", text: "", dirty: false }], current = 0, confirmCloseIndex = -1
    function scheduleSave() {}
    function isDraw() { return true }
    var live = { requestPaint() {} }, pad = { width: 400, height: 300, forceActiveFocus() {} }`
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
  assert.equal(c.strokes[0].pts.length, 8) // the tiny move is skipped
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
