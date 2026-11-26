.pragma library
// Text helpers with no UI: Markdown first lines, file names, and keeping
// characters typed as text from turning into formatting. tests/ runs this file.

function escapeHtml(t) { return String(t).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;") }

// A note from before formatting: every line becomes its own paragraph and
// characters Markdown would treat as formatting are escaped.
function plainToMarkdown(text) {
  return String(text || "").split("\n").map(function(line) {
    if (line.trim() === "") return "&nbsp;"
    // Leading spaces would make an indented code block: keep them as non-breaking spaces.
    var indent = line.match(/^[ \t]*/)[0].replace(/\t/g, "    ")
    return indent.replace(/ /g, "&nbsp;") + line.slice(line.match(/^[ \t]*/)[0].length).replace(/([\\`*_{}\[\]<>()#+\-.!|~&])/g, "\\$1")
  }).join("\n\n").replace(/(\n\n&nbsp;)+$/, "") + "\n"
}

// First line of a Markdown note as plain text.
function markdownFirstLine(md) {
  var lines = String(md || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].replace(/&nbsp;/g, "").replace(/!\[[^\]]*\]\([^)]*\)/g, "").replace(/\[\[([^\]]+)\]\]/g, "$1")
      .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1").replace(/^\s*(#+|[-*+]|\d+\.)\s+/, "")
      .replace(/\\(.)|(\*\*|__|~~|\*|_|`)/g, function(m, escaped) { return escaped || "" }).trim()
    if (line) return line
  }
  return ""
}

// A first line made safe and short for a file name: cut at the last word
// break before 32 characters. `untitled` when nothing is left.
function baseName(line, untitled) {
  line = String(line || "").replace(/[\/\\:*?"<>|\x00-\x1f]/g, "").replace(/^\.+/, "").replace(/\s+/g, " ").trim()
  if (line.length > 32) {
    var cutAt = line.lastIndexOf(" ", 32)
    line = line.slice(0, cutAt > 12 ? cutAt : 32).trim()
  }
  return line || untitled
}

// `base` + ext, or `base 2` + ext, 3… when another tab (not index `skip`) already uses the name.
function uniqueName(base, skip, list, ext) {
  ext = ext || ".md"
  var taken = function(name) {
    return list.some(function(t, i) { return i !== skip && t.file.toLowerCase() === name.toLowerCase() })
  }
  var name = base + ext, n = 2
  while (taken(name)) name = base + " " + (n++) + ext
  return name
}

// Qt's Markdown writer leaves a typed _, ~ or * unescaped in places, so it
// reads back as underline, strikethrough or italic. Before writing, these
// characters in the document's text (never inside tags) become private-use
// stand-ins; after writing, the stand-ins become escaped characters. Markers
// the writer adds for real formatting are untouched.
var literals = { "_": "\ue000", "~": "\ue001", "*": "\ue002" }

function protectLiterals(html) {
  var at = html.indexOf("<body")
  if (at < 0) at = 0
  return html.slice(0, at) + html.slice(at).replace(/(^|>)([^<]*)/g, function(m, gt, text) {
    return gt + text.replace(/[_~*]/g, function(c) { return literals[c] })
  })
}

function restoreLiterals(md) {
  return md.replace(/\ue000/g, "\\_").replace(/\ue001/g, "\\~").replace(/\ue002/g, "\\*")
}

// Pictures in a note load only from the notes folder: an image whose address
// has a scheme (https:, file:, data:…), starts at / or climbs out with ..
// is dropped, so opening a note never fetches anything or reads other files.
function localImagesOnly(html) {
  return html.replace(/<img [^>]*>/g, function(tag) {
    var src = (tag.match(/ src="([^"]*)"/) || [])[1] || ""
    var local = !/^[a-z][a-z0-9+.-]*:/i.test(src) && src.charAt(0) !== "/" && !/(^|\/)\.\.(\/|$)/.test(decodeURIComponent(src))
    return local ? tag : ""
  })
}

// Ctrl+click opens only web and mail links, never files or other programs.
function isOpenableLink(url) { return /^(https?:|mailto:)/i.test(String(url)) }

// Where `query` occurs in `text`, ignoring case: the start offset of each
// match, left to right, not overlapping. The query is literal text.
function findAll(text, query) {
  if (!query) return []
  var re = new RegExp(String(query).replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "gi"), out = [], m
  while ((m = re.exec(String(text)))) out.push(m.index)
  return out
}

// A reminder written in a line: "@15:00", "@3pm", "@3:30pm", "in 25m",
// "in 2h", "in 1h30m". Returns { minutes, message, at } (minutes from `now`,
// at least 1; a time already past today means tomorrow) or null.
function parseReminder(line, now) {
  var text = String(line || "").replace(/^⏰\s*/, ""), m, minutes = -1, at = null
  if ((m = text.match(/(^|\s)@(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?=\s|$)/i))) {
    var h = Number(m[2]), min = Number(m[3] || 0), ap = (m[4] || "").toLowerCase()
    if (ap === "pm" && h < 12) h += 12
    if (ap === "am" && h === 12) h = 0
    if (h > 23 || min > 59 || (!ap && !m[3])) m = null   // "@3" alone is too vague
    else {
      at = new Date(now.getFullYear(), now.getMonth(), now.getDate(), h, min, 0)
      if (at <= now) at = new Date(at.getTime() + 24 * 3600 * 1000)
      minutes = Math.max(1, Math.ceil((at - now) / 60000))
    }
  }
  if (minutes < 0 && (m = text.match(/(^|\s)in\s+(?:(\d+)\s*h(?:ours?|rs?)?)?\s*(?:(\d+)\s*m(?:in(?:utes?)?)?)?(?=\s|$)/i)) && (m[2] || m[3])) {
    minutes = Math.max(1, Number(m[2] || 0) * 60 + Number(m[3] || 0))
    at = new Date(now.getTime() + minutes * 60000)
  }
  if (minutes < 0) return null
  var message = text.replace(m[0], " ").replace(/\s+/g, " ").trim()
  return { minutes: minutes, message: message || "Reminder", at: at }
}

// Links between notes: [[Name]] in the file, a note: link in the editor.
function wikiToLinks(md) {
  return String(md).replace(/(^|[^\\])\[\[([^\[\]\n]{1,200})\]\]/g, function(all, pre, name) {
    // ( and ) are escaped too, or the link's ")" would end early
    return pre + "[" + name + "](note:" + encodeURIComponent(name).replace(/[()]/g, function(c) { return c === "(" ? "%28" : "%29" }) + ")"
  })
}
function linksToWiki(md) {
  return String(md)
    .replace(/\[([^\]\n]*)\]\(note:([^)\s]*)\)/g, function(all, label, target) {
      var name = label
      try { name = decodeURIComponent(target) } catch (e) {}
      return "[[" + name + "]]"
    })
    // typed as text: the writer escaped the brackets
    .replace(/\\?\[\\?\[((?:[^\[\]\n\\]|\\.){1,200})\\?\]\\?\]/g, function(all, name) {
      return "[[" + name.replace(/\\(.)/g, "$1") + "]]"
    })
}

// One Markdown paragraph turned into a checklist item, or ticked / unticked.
function toggleChecklist(block) {
  var b = String(block)
  if (/^\s*[-*] \[ \] /.test(b) || /^\s*[-*] \[ \]$/.test(b)) return b.replace(/\[ \]/, "[x]")
  if (/^\s*[-*] \[[xX]\]/.test(b)) return b.replace(/\[[xX]\]/, "[ ]")
  if (/^\s*[-*] /.test(b)) return b.replace(/^(\s*[-*] )/, "$1[ ] ")
  if (b === "&nbsp;" || b.trim() === "") return "- [ ] "
  return "- [ ] " + b
}

// A #tag query matches the whole tag only (#work, not #workshop).
function tagMatches(text, tag) {
  var t = String(tag).replace(/^#/, "").replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  return t !== "" && new RegExp("(^|[\\s(])#" + t + "(?![\\w-])", "i").test(String(text))
}
