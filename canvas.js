.pragma library
// Canvas logic with no UI: the stroke list, its .svg form, hit testing and the
// view maths. Notes.qml keeps the state and the drawing; tests/ runs this file
// directly. A stroke is { c: "ink" | "accent" | "#rrggbb", w, pts: [x, y, …],
// pr?: [pressure per point] }; a picture is { img: "images/…", x, y, w, h }.
// A text box is { txt, x, y, size, c } (x, y its top left); a highlighter
// stroke has hl: true and is drawn see-through.
// Coordinates are canvas units: screen = unit * view.s + (view.x, view.y).

function esc(t) { return String(t).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;") }

// colors: { ink, accent, bg } as "#rrggbb"; ink and accent follow the theme.
function colorOf(s, colors) { return s.c === "accent" ? colors.accent : s.c === "ink" ? colors.ink : s.c }

// A pen pressure (0–1) as a share of the pen width; light touches stay visible.
function pressureScale(p) { return 0.3 + 0.7 * Math.max(0, Math.min(1, p)) }

// How see-through a highlighter stroke is, and its width.
var highlightOpacity = 0.35
var highlightWidth = 18

function isText(s) { return typeof s.txt === "string" }

// The box a picture or text box takes (text is measured roughly: the canvas
// font is monospace, about 0.6 of the size per character).
function itemBox(s) {
  if (isText(s)) return { x: s.x, y: s.y, w: Math.max(1, s.txt.length) * s.size * 0.6, h: s.size * 1.25 }
  return { x: s.x, y: s.y, w: s.w, h: s.h }
}

function unescapeXml(t) { return String(t).replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, "&") }

function svgText(list, colors) {
  if (!list.length) return ""
  var x0 = Infinity, y0 = Infinity, w = 0, h = 0, body = ""
  for (var i = 0; i < list.length; i++) {
    var s = list[i], pairs = []
    if (isText(s)) {
      var tb = itemBox(s)
      x0 = Math.min(x0, s.x); y0 = Math.min(y0, s.y)
      w = Math.max(w, s.x + tb.w); h = Math.max(h, s.y + tb.h)
      body += '<text class="' + (s.c.charAt(0) === "#" ? "pen" : s.c) + '" x="' + s.x + '" y="' + (s.y + s.size) + '" font-size="' + s.size
        + '" font-family="monospace" fill="' + colorOf(s, colors) + '" stroke="none">' + esc(s.txt) + '</text>\n'
      continue
    }
    if (s.img) {
      x0 = Math.min(x0, s.x); y0 = Math.min(y0, s.y)
      w = Math.max(w, s.x + s.w); h = Math.max(h, s.y + s.h)
      body += '<image href="' + esc(s.img) + '" x="' + s.x + '" y="' + s.y + '" width="' + s.w + '" height="' + s.h + '" preserveAspectRatio="none"/>\n'
      continue
    }
    for (var j = 0; j < s.pts.length; j += 2) {
      x0 = Math.min(x0, s.pts[j] - s.w); y0 = Math.min(y0, s.pts[j + 1] - s.w)
      w = Math.max(w, s.pts[j] + s.w); h = Math.max(h, s.pts[j + 1] + s.w)
      pairs.push(s.pts[j] + "," + s.pts[j + 1])
    }
    // Other viewers draw one width; data-pressure keeps the pen's per-point pressure for this app.
    body += '<polyline class="' + (s.c.charAt(0) === "#" ? "pen" : s.c) + '" stroke="' + colorOf(s, colors) + '" stroke-width="' + s.w + '" points="' + pairs.join(" ") + '"'
      + (s.hl ? ' stroke-opacity="' + highlightOpacity + '"' : "")
      + (s.pr ? ' data-pressure="' + s.pr.join(" ") + '"' : "") + '/>\n'
  }
  x0 = Math.floor(Math.min(0, x0 - 8)); y0 = Math.floor(Math.min(0, y0 - 8))
  w = Math.ceil(w + 8) - x0; h = Math.ceil(h + 8) - y0
  return '<svg xmlns="http://www.w3.org/2000/svg" width="' + w + '" height="' + h + '" viewBox="' + x0 + ' ' + y0 + ' ' + w + ' ' + h + '">\n'
    + '<rect x="' + x0 + '" y="' + y0 + '" width="' + w + '" height="' + h + '" fill="' + colors.bg + '"/>\n'
    + '<g fill="none" stroke-linecap="round" stroke-linejoin="round">\n' + body + '</g>\n</svg>\n'
}

// Reads back what svgText wrote; anything else in the file is ignored.
function parseSvg(text) {
  var out = [], re = /<(polyline|image) [^>]*>|<text ([^>]*)>([^<]*)<\/text>/g, m
  var attr = function(tag, name) { var a = tag.match(new RegExp(" " + name + '="([^"]*)"')); return a ? a[1] : "" }
  var numbers = function(v) { return v.trim().split(/[\s,]+/).filter(function(x) { return x !== "" }).map(Number).filter(isFinite) }
  while ((m = re.exec(String(text || "")))) {
    var tag = m[0]
    if (!m[1]) {
      // A text box: its colour token, position, size and text.
      var ta = " " + m[2], tx = Number(attr(ta, "x")), ty = Number(attr(ta, "y")), size = Number(attr(ta, "font-size"))
      var txt = unescapeXml(m[3]).slice(0, 1000), tcls = attr(ta, "class"), fill = attr(ta, "fill")
      if (txt && isFinite(tx) && isFinite(ty) && size >= 6 && size <= 200)
        out.push({ txt: txt, x: tx, y: ty - size, size: size,
                   c: tcls === "accent" || tcls === "ink" ? tcls : /^#[0-9a-fA-F]{6}$/.test(fill) ? fill.toLowerCase() : "ink" })
      continue
    }
    if (m[1] === "image") {
      // Only a picture in this canvas folder's images/, never a path out of it.
      var href = attr(tag, "href"), box = [attr(tag, "x"), attr(tag, "y"), attr(tag, "width"), attr(tag, "height")].map(Number)
      if (/^images\/[^\/]+$/.test(href) && box.every(isFinite) && box[2] > 0 && box[3] > 0)
        out.push({ img: href, x: box[0], y: box[1], w: box[2], h: box[3] })
      continue
    }
    var pts = numbers(attr(tag, "points"))
    if (pts.length % 2) pts.pop()
    if (pts.length === 2) pts.push(pts[0], pts[1])
    if (!pts.length) continue
    var cls = attr(tag, "class"), stroke = attr(tag, "stroke")
    var s = { c: cls === "accent" || cls === "ink" ? cls : /^#[0-9a-fA-F]{6}$/.test(stroke) ? stroke.toLowerCase() : "ink",
              w: Math.max(1, Math.min(40, Number(attr(tag, "stroke-width")) || 3)), pts: pts }
    if (Number(attr(tag, "stroke-opacity") || 1) < 1) s.hl = true
    var pr = numbers(attr(tag, "data-pressure"))
    if (pr.length === pts.length / 2) s.pr = pr.map(function(p) { return Math.max(0, Math.min(1, p)) })
    out.push(s)
  }
  return out
}

// The list without the strokes the eraser at (x, y) touches; pictures stay.
// Returns the same list when nothing was hit.
function erase(list, x, y, scale) {
  var next = list.filter(function(s) {
    if (s.img) return true
    if (isText(s)) { var b = itemBox(s), m = 6 / scale; return !(x >= b.x - m && x <= b.x + b.w + m && y >= b.y - m && y <= b.y + b.h + m) }
    var r = s.w / 2 + 6 / scale
    for (var i = 0; i < s.pts.length; i += 2)
      if (Math.abs(s.pts[i] - x) < r && Math.abs(s.pts[i + 1] - y) < r) return false
    return true
  })
  return next.length === list.length ? list : next
}

// The top picture or text box at (x, y): { i, mode: "resize" near its
// bottom-right corner, else "move" }, or null.
function hitImage(list, x, y, scale) {
  var handle = 12 / scale
  for (var i = list.length - 1; i >= 0; i--) {
    var s = list[i]
    if (!s.img && !isText(s)) continue
    var b = itemBox(s)
    var corner = Math.abs(x - (b.x + b.w)) < handle && Math.abs(y - (b.y + b.h)) < handle
    if (corner || (x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h)) return { i: i, mode: corner ? "resize" : "move" }
  }
  return null
}

// A picture or text box moved, or resized from its corner keeping its shape, by (dx, dy).
function dragImage(o, mode, dx, dy) {
  if (isText(o)) {
    var t = { txt: o.txt, x: o.x, y: o.y, size: o.size, c: o.c }
    if (mode === "move") { t.x = Math.round(o.x + dx); t.y = Math.round(o.y + dy) }
    else { var w0 = itemBox(o).w; t.size = Math.max(6, Math.min(200, Math.round(o.size * (w0 + dx) / w0))) }
    return t
  }
  var n = { img: o.img, x: o.x, y: o.y, w: o.w, h: o.h }
  if (mode === "move") { n.x = Math.round(o.x + dx); n.y = Math.round(o.y + dy) }
  else { n.w = Math.max(20, Math.round(o.w + dx)); n.h = Math.round(n.w * o.h / o.w) }
  return n
}

// Where a new picture goes: centred in the visible part of the pad, at most 60% of its width.
function placeImage(nw, nh, padW, padH, view) {
  var w = Math.round(Math.min(nw, 0.6 * padW / view.s)), h = Math.round(w * nh / nw)
  return { x: Math.round((padW / 2 - view.x) / view.s - w / 2), y: Math.round((padH / 2 - view.y) / view.s - h / 2), w: w, h: h }
}

// Zoom by `factor` within [min, max], keeping the screen point (px, py) still.
function zoomView(view, px, py, factor, min, max) {
  var s = Math.max(min, Math.min(max, view.s * factor)), f = s / view.s
  return { s: s, x: px - (px - view.x) * f, y: py - (py - view.y) * f }
}

// A view read from disk: finite numbers, zoom in range, else the default.
function sanitizeView(v, min, max) {
  if (!v || ![v.s, v.x, v.y].every(function(n) { return typeof n === "number" && isFinite(n) })) return { s: 1, x: 0, y: 0 }
  return { s: Math.max(min, Math.min(max, v.s)), x: Math.max(-1e6, Math.min(1e6, v.x)), y: Math.max(-1e6, Math.min(1e6, v.y)) }
}

// Fewer points for the same line (Douglas-Peucker): points closer than `tol`
// to the simplified line go. Pressure values follow the points they belong to.
function simplify(pts, pr, tol) {
  var n = pts.length / 2
  if (n <= 2) return { pts: pts, pr: pr }
  var keep = []; for (var k = 0; k < n; k++) keep.push(false)
  keep[0] = keep[n - 1] = true
  var stack = [[0, n - 1]]
  while (stack.length) {
    var seg = stack.pop(), a = seg[0], b = seg[1], ax = pts[2 * a], ay = pts[2 * a + 1], bx = pts[2 * b], by = pts[2 * b + 1]
    var dx = bx - ax, dy = by - ay, len = Math.sqrt(dx * dx + dy * dy), far = -1, best = 0
    for (var i = a + 1; i < b; i++) {
      var px = pts[2 * i], py = pts[2 * i + 1]
      var d = len ? Math.abs(dy * px - dx * py + bx * ay - by * ax) / len : Math.sqrt((px - ax) * (px - ax) + (py - ay) * (py - ay))
      if (d > best) { best = d; far = i }
    }
    if (far >= 0 && best > tol) { keep[far] = true; stack.push([a, far], [far, b]) }
  }
  var outPts = [], outPr = pr ? [] : undefined
  for (var j = 0; j < n; j++) if (keep[j]) { outPts.push(pts[2 * j], pts[2 * j + 1]); if (pr) outPr.push(pr[j]) }
  return { pts: outPts, pr: outPr }
}

// Everything on the canvas, as one box (null when empty).
function bounds(list) {
  var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity
  for (var i = 0; i < list.length; i++) {
    var s = list[i]
    if (s.img || isText(s)) {
      var b = itemBox(s)
      x0 = Math.min(x0, b.x); y0 = Math.min(y0, b.y); x1 = Math.max(x1, b.x + b.w); y1 = Math.max(y1, b.y + b.h)
      continue
    }
    for (var j = 0; j < s.pts.length; j += 2) {
      x0 = Math.min(x0, s.pts[j] - s.w / 2); y0 = Math.min(y0, s.pts[j + 1] - s.w / 2)
      x1 = Math.max(x1, s.pts[j] + s.w / 2); y1 = Math.max(y1, s.pts[j + 1] + s.w / 2)
    }
  }
  return x0 === Infinity ? null : { x: x0, y: y0, w: x1 - x0, h: y1 - y0 }
}

// The view that shows the box whole, centred, with a margin.
function fitView(b, padW, padH, min, max) {
  if (!b) return { s: 1, x: 0, y: 0 }
  var s = Math.max(min, Math.min(max, Math.min((padW - 80) / Math.max(1, b.w), (padH - 80) / Math.max(1, b.h))))
  return { s: s, x: padW / 2 - (b.x + b.w / 2) * s, y: padH / 2 - (b.y + b.h / 2) * s }
}

// A rough line, rectangle or ellipse, cleaned up: the points of the clean
// shape, or null when the stroke is none of these closely enough.
function recognize(pts) {
  var n = pts.length / 2
  if (n < 6) return null
  var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity, i
  for (i = 0; i < n; i++) {
    x0 = Math.min(x0, pts[2 * i]); x1 = Math.max(x1, pts[2 * i]); y0 = Math.min(y0, pts[2 * i + 1]); y1 = Math.max(y1, pts[2 * i + 1])
  }
  var w = x1 - x0, h = y1 - y0, diag = Math.sqrt(w * w + h * h)
  if (diag < 24) return null
  var sx = pts[0], sy = pts[1], ex = pts[2 * n - 2], ey = pts[2 * n - 1]
  var len = Math.sqrt((ex - sx) * (ex - sx) + (ey - sy) * (ey - sy))
  var r = function(v) { return Math.round(v * 10) / 10 }
  // A line: every point close to the segment from the first point to the last.
  if (len > 0.6 * diag) {
    var worst = 0
    for (i = 0; i < n; i++) worst = Math.max(worst, Math.abs((ey - sy) * pts[2 * i] - (ex - sx) * pts[2 * i + 1] + ex * sy - ey * sx) / len)
    return worst < 0.06 * len ? [r(sx), r(sy), r(ex), r(ey)] : null
  }
  // A closed shape: the end comes back near the start.
  if (len > 0.25 * diag || w < 12 || h < 12) return null
  var cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, rx = w / 2, ry = h / 2, eErr = 0, rErr = 0
  for (i = 0; i < n; i++) {
    var px = pts[2 * i], py = pts[2 * i + 1]
    var q = Math.sqrt(((px - cx) / rx) * ((px - cx) / rx) + ((py - cy) / ry) * ((py - cy) / ry))
    eErr += Math.abs(q - 1) * (rx + ry) / 2
    rErr += Math.min(Math.abs(px - x0), Math.abs(px - x1), Math.abs(py - y0), Math.abs(py - y1))
  }
  eErr /= n * diag; rErr /= n * diag
  if (Math.min(eErr, rErr) > 0.05) return null
  if (rErr <= eErr) return [r(x0), r(y0), r(x1), r(y0), r(x1), r(y1), r(x0), r(y1), r(x0), r(y0)]
  var out = []
  for (i = 0; i <= 48; i++) { var a = 2 * Math.PI * i / 48; out.push(r(cx + rx * Math.cos(a)), r(cy + ry * Math.sin(a))) }
  return out
}
