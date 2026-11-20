// Canvas logic checks: node --test tests/
// The drawing functions are lifted out of Notes.qml and run with small stubs.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'

function load() {
  const src = fs.readFileSync(new URL('../Notes.qml', import.meta.url), 'utf8')
  let block = src.slice(src.indexOf('  // ---- Drawing ----'), src.indexOf('  Component.onCompleted: {\n    var sample'))
  block = block.replace(/^  (?:readonly )?property (?:var|string|int|bool|real) (\w+): (.*)$/gm, 'var $1 = $2')
  const stubs = `
    var Color = { accent: "#7a9" }, root = { fgColor: "#eee", bgColor: "#111" }
    var tabs = [{ file: "Canvas.svg", text: "", dirty: false }], current = 0, confirmCloseIndex = -1
    function scheduleSave() {}
    function isDraw() { return true }
    function escapeHtml(t) { return t }
    var drawDir = "/x", live = { requestPaint() {} }, pad = { width: 400, height: 300 }`
  return new Function(stubs + block + `
    return { get strokes() { return strokes }, get undo() { return undoStack }, get redo() { return redoStack },
      get sel() { return selectedImage }, get view() { return [viewScale, panX, panY] }, tabs,
      set: setStrokes, tool(t) { drawTool = t },
      penDown, penMove, penUp, undoDraw, redoDraw, clearDrawing, svgText, parseSvg,
      zoomAt, resetView, handDown, handMove, handUp, deleteSelectedImage }`)()
}

test('strokes: draw, dot, save and reload', () => {
  const c = load()
  c.penDown(10, 10); c.penMove(20, 20); c.penMove(20.5, 20.2); c.penMove(30, 25); c.penUp()
  assert.equal(c.strokes[0].pts.length, 8) // the tiny move is skipped
  c.penDown(100, 100); c.penUp()
  assert.equal(c.strokes.length, 2)
  assert.deepEqual(c.parseSvg(c.tabs[0].text), c.strokes)
  assert.deepEqual(c.parseSvg(c.svgText([{ c: '#61afef', w: 4, pts: [-50, -20, 2, 2] }])), [{ c: '#61afef', w: 4, pts: [-50, -20, 2, 2] }])
})

test('eraser, undo, redo, clear', () => {
  const c = load()
  c.penDown(10, 10); c.penMove(30, 30); c.penUp()
  c.penDown(100, 100); c.penUp()
  c.tool('eraser'); c.penDown(0, 0); c.penMove(99, 101); c.penUp()
  assert.equal(c.strokes.length, 1)
  c.undoDraw(); assert.equal(c.strokes.length, 2)
  c.redoDraw(); assert.equal(c.strokes.length, 1)
  c.clearDrawing(); assert.equal(c.tabs[0].text, '')
  c.undoDraw(); assert.equal(c.strokes.length, 1)
})

test('zoom keeps the pointed spot still and stays in range', () => {
  const c = load()
  c.zoomAt(100, 50, 2); assert.deepEqual(c.view, [2, -100, -50])
  c.zoomAt(0, 0, 100); assert.equal(c.view[0], 4)
  c.resetView(); assert.deepEqual(c.view, [1, 0, 0])
})

test('pictures: save, eraser, move, resize, delete', () => {
  const c = load()
  c.set([{ img: 'images/p.png', x: 10, y: 10, w: 100, h: 50 }, { c: 'ink', w: 2, pts: [20, 20, 30, 30] }])
  assert.deepEqual(c.parseSvg(c.svgText(c.strokes)), c.strokes)
  assert.equal(c.parseSvg('<image href="../../.ssh/id" x="0" y="0" width="5" height="5"/>').length, 0)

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
})
