.pragma library
// Canvas logic with no UI: the stroke list, its .svg form, hit testing and the
// view maths. Notes.qml keeps the state and the drawing; tests/ runs this file
// directly. A stroke is { c: "ink" | "accent" | "#rrggbb", w, pts: [x, y, …],
// pr?: [pressure per point] }; a picture is { img: "images/…", x, y, w, h }.
// Coordinates are canvas units: screen = unit * view.s + (view.x, view.y).

function esc(t) { return String(t).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;") }

// colors: { ink, accent, bg } as "#rrggbb"; ink and accent follow the theme.
function colorOf(s, colors) { return s.c === "accent" ? colors.accent : s.c === "ink" ? colors.ink : s.c }

// A pen pressure (0–1) as a share of the pen width; light touches stay visible.
function pressureScale(p) { return 0.3 + 0.7 * Math.max(0, Math.min(1, p)) }

function svgText(list, colors) {
  if (!list.length) return ""
  var x0 = Infinity, y0 = Infinity, w = 0, h = 0, body = ""
  for (var i = 0; i < list.length; i++) {
    var s = list[i], pairs = []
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
  var out = [], re = /<(polyline|image) [^>]*>/g, m
  var attr = function(tag, name) { var a = tag.match(new RegExp(" " + name + '="([^"]*)"')); return a ? a[1] : "" }
  var numbers = function(v) { return v.trim().split(/[\s,]+/).filter(function(x) { return x !== "" }).map(Number).filter(isFinite) }
  while ((m = re.exec(String(text || "")))) {
    var tag = m[0]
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
    var r = s.w / 2 + 6 / scale
    for (var i = 0; i < s.pts.length; i += 2)
      if (Math.abs(s.pts[i] - x) < r && Math.abs(s.pts[i + 1] - y) < r) return false
    return true
  })
  return next.length === list.length ? list : next
}

// The top picture at (x, y): { i, mode: "resize" near its bottom-right corner, else "move" }, or null.
function hitImage(list, x, y, scale) {
  var handle = 12 / scale
  for (var i = list.length - 1; i >= 0; i--) {
    var s = list[i]
    if (!s.img) continue
    var corner = Math.abs(x - (s.x + s.w)) < handle && Math.abs(y - (s.y + s.h)) < handle
    if (corner || (x >= s.x && x <= s.x + s.w && y >= s.y && y <= s.y + s.h)) return { i: i, mode: corner ? "resize" : "move" }
  }
  return null
}

// A picture moved, or resized from its corner keeping its shape, by (dx, dy).
function dragImage(o, mode, dx, dy) {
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
