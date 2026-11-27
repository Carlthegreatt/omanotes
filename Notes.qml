import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import QtQuick.Dialogs
import qs.Commons
import qs.Commons as Commons
import "canvas.js" as Ink
import "names.js" as Names

// Notes: a plain, glassy scratch pad with tabs. The shell toggles it (Super+Z).
// Every tab is its own Markdown file in ~/Documents/Notes/Scratchpad, named
// after its first line and written
// atomically a moment after each keystroke; tab order, window geometry and
// settings live in .scratchpad.json beside them. The window itself is a
// floating, pinned Hyprland window (rule in ~/.config/hypr/looknfeel.lua).
// The editor shows Markdown formatted (bold, italic, strikethrough, links,
// images) and saves it back as Markdown, one paragraph per line. It edits
// rich text; a hidden converter with a proportional font turns that into
// Markdown, because Qt writes any monospace text (the theme font) as code.
// A tab can instead be a canvas, for drawing: an .svg file of pen strokes, drawn on a
// canvas in the theme's colours (Ctrl+D turns an empty tab into one).
Item {
  id: root

  property var shell: null
  // The plugin's service (Service.qml), handed over by the shell: the bar icon
  // reads from it whether the window is open and whether something needs attention.
  property var service: null
  property var manifest: null
  property bool opened: false

  readonly property string home: Quickshell.env("HOME") || ""
  readonly property string notesDir: home + "/Documents/Notes/Scratchpad"
  readonly property string trashDir: notesDir + "/.trash"
  readonly property string textDir: notesDir + "/Notes"        // notes, and their images/
  readonly property string drawDir: notesDir + "/Canvases"
  function pathOf(file) { return (/\.svg$/i.test(file) ? drawDir : textDir) + "/" + file }
  readonly property string indexPath: notesDir + "/.scratchpad.json"
  readonly property string legacyPath: home + "/.local/state/omarchy/carl.notes.json"

  // x/y < 0 means "centre on the screen".
  readonly property var defaults: ({ fontSize: 16, opacity: 0.55, radius: 14, dots: true, toolbar: false, theme: "auto", x: -1, y: -1, w: 760, h: 480,
                                      hideOnBlur: false, newOnOpen: false, narrow: false, confirmClose: true, autoClean: false, lastClean: 0, barIcon: true, wordCount: false, penCustom: "" })
  readonly property int minW: 360
  readonly property int pad: 28     // one inset for tabs, text and the dot grid, on every side
  readonly property int minH: 220

  // Tabs are { file, text, cursor, dirty, onDisk, md }. `text` is Markdown
  // (md: true), or a plain note from before formatting (md: false) that is
  // converted the first time it's shown. The array is reassigned when tabs are
  // added or removed; text edits mutate in place and bump `revision`.
  property var tabs: []
  property int current: 0
  property var settings: defaults
  property int revision: 0
  property var closedStack: []      // for Ctrl+Shift+T, this session only

  property bool loaded: false
  property int pendingWrites: 0     // files with a write or delete still in flight
  property var writeQueue: ({})     // path -> { busy, next }: one operation per file at a time
  property string saveError: ""
  property bool settingsOpen: false
  readonly property string pluginId: (manifest && manifest.id) || "io.github.carlthegreatt.omanotes"
  property string settingsTab: "general"  // "general" or "prefs"; kept while the shell runs
  property bool plusMenuOpen: false  // right-click on +
  property string modal: ""         // "", "notes", "guide" or "welcome"
  // The welcome tour: shown on first use (no index and no notes yet), and from Settings.
  readonly property int tourSteps: 5
  property int tourStep: 0
  function showTour() { settingsOpen = false; tourStep = 0; modal = "welcome" }
  function tourNext() { if (tourStep < tourSteps - 1) tourStep++; else { modal = ""; focusMain() } }
  property var noteEntries: []      // for the notes list: { name, path, trashed, tabIndex, search }
  property string notesQuery: ""
  // Matches the name or the text of a note (canvases by name).
  readonly property var shownEntries: {
    var q = notesQuery.trim().toLowerCase()
    if (/^#[^\s#]+$/.test(q)) return noteEntries.filter(function(e) { return Names.tagMatches(e.search, q) })   // #tag: whole tags only
    return q ? noteEntries.filter(function(e) { return e.search.indexOf(q) >= 0 }) : noteEntries
  }
  readonly property bool isSaved: loaded && saveError === "" && !hasConflict && pendingWrites === 0 && !saveTimer.running
  property string notice: ""        // a passing message, e.g. an image that couldn't be added
  Timer { id: noticeTimer; interval: 6000; onTriggered: root.notice = "" }
  function showNotice(text) { notice = text; noticeTimer.restart() }
  // A tab whose file changed in another app while it had unsaved edits waits for a choice.
  readonly property bool hasConflict: { revision; return tabs.some(function(t) { return !!t.conflict }) }
  readonly property bool needsAttention: saveError !== "" || hasConflict
  function publish() {
    var svc = service || (shell && typeof shell.serviceFor === "function" ? shell.serviceFor(pluginId) : null)
    if (!svc) return
    service = svc
    svc.open = opened
    svc.problem = needsAttention
    svc.showIcon = settings.barIcon
  }
  onOpenedChanged: publish()
  onNeedsAttentionChanged: publish()
  onServiceChanged: publish()
  onSettingsChanged: publish()
  property int confirmCloseIndex: -1
  property bool editorDirty: false  // the editor changed since its text was last copied into the tab
  property bool loadingText: false  // set while showCurrent() fills the editor


  readonly property bool drawing: { revision; return isDraw(tabs[current]) }
  function isDraw(tab) { return !!tab && /\.svg$/i.test(tab.file) }
  function focusMain() { (drawing ? pad : editor).forceActiveFocus() }

  readonly property int radius: settings.radius
  readonly property string fontFamily: Style.font.family
  // "auto" follows the Omarchy theme; dark and light are fixed palettes (the accent stays the theme's).
  readonly property string theme: settings.theme
  readonly property color bgColor: theme === "light" ? "#f4f3ef" : theme === "dark" ? "#16181c" : Color.background
  readonly property color fgColor: theme === "light" ? "#24262b" : theme === "dark" ? "#e4e4e0" : Color.foreground
  readonly property color mutedColor: theme === "light" ? "#80838a" : theme === "dark" ? "#7d8088" : Color.muted
  readonly property color fg: root.fgColor
  function tint(a) { return Qt.rgba(fg.r, fg.g, fg.b, a) }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Shell contract ----------------------------------------------------
  // Payload may name a modal to show: omarchy-shell shell summon io.github.carlthegreatt.omanotes '{"modal":"guide"}'.
  function open(payloadJson) {
    // With "hide when clicking outside", a click on the bar icon first clears the
    // grab (hiding the window), then its toggle arrives: keep it hidden.
    if (Date.now() - hiddenByClickAt < 500 && String(payloadJson || "{}").trim() === "{}") {
      Qt.callLater(dismiss)   // tells the shell it's closed again, so the next toggle works
      return
    }
    opened = true
    var payload = {}
    try { payload = JSON.parse(payloadJson || "{}") || {} } catch (e) {}
    var asked = payload.daily === true || payload.paste === true || payload["new"] === true || !!payload.modal
    if (loaded) applyOpenOptions(payload)
    else pendingOpen = payload            // applied when the notes have loaded
    try {
      var m = payload.modal
      if (m === "notes") showNotes()
      else if (m === "guide") { settingsOpen = false; readShortcut(); modal = "guide" }
      else if (m === "welcome") showTour()
      else if (m === "settings" || m === "preferences") { modal = ""; settingsTab = m === "preferences" ? "prefs" : "general"; settingsOpen = true }
      else if (m === "format") setSetting("toolbar", true)
    } catch (e) {}
    if (mapped) return
    // Preference: each opening starts on an empty note (an empty one already open is reused).
    if (settings.newOnOpen && loaded && !asked) {
      syncCurrent()
      if (drawing || tabs[current].text.trim() !== "") newTab(false)
    }
    maybeAutoClean()
    if (loaded) checkAllDisks()
    placeProc.command = ["hyprctl", "eval", placementLua()]
    placeProc.running = true
    mapFallback.restart()
  }

  // Preference: hide on a click outside the window, the way Omarchy's popups
  // close: Hyprland's focus grab is cleared by a click anywhere else (not by
  // focus moving on its own). Paused while the image picker is open.
  property bool pickerOpen: false
  HyprlandFocusGrab {
    id: outsideClick
    windows: [window]
    active: root.settings.hideOnBlur && root.opened && root.mapped && !root.pickerOpen
    onCleared: {
      // Hyprland ends the grab itself; bind it again for the next opening.
      outsideClick.active = Qt.binding(function() { return root.settings.hideOnBlur && root.opened && root.mapped && !root.pickerOpen })
      if (root.opened) { root.hiddenByClickAt = Date.now(); root.dismiss() }
    }
  }
  property real hiddenByClickAt: 0

  // Open options that act on notes: {"daily":true}, {"paste":true} (a screenshot
  // or text on the clipboard goes into the open note or canvas), {"new":true}.
  property var pendingOpen: null
  function applyOpenOptions(payload) {
    if (payload.daily === true) openDaily()
    if (payload.paste === true) Qt.callLater(pasteClipboard)
    if (payload["new"] === true) {
      syncCurrent()
      if (drawing || tabs[current].text.trim() !== "") newTab(false)
      Qt.callLater(focusMain)
    }
  }

  // If hyprctl can't run, open anyway (centred) instead of never showing.
  Timer { id: mapFallback; interval: 500; onTriggered: if (root.opened && !root.mapped) root.mapped = true }

  // Ask Hyprland where the window is before unmapping it, so it reopens in
  // the same place and size.
  function close() {
    if (!opened) return
    save()
    opened = false
    settingsOpen = false
    confirmCloseIndex = -1
    geometryProc.running = true
  }

  function dismiss() {
    if (shell && typeof shell.hide === "function") shell.hide(pluginId)
    else close()
  }

  // ---- Files -------------------------------------------------------------
  Component { id: readerComp; FileView { blockLoading: true; printErrors: false } }
  Component { id: writerComp; FileView { preload: false; atomicWrites: true; printErrors: false } }

  function readFile(path) {
    var fv = readerComp.createObject(root, { path: path })
    var text = fv.text()
    fv.destroy()
    return text
  }

  // Writes and deletes go through one queue per file: an older write can
  // never land after a newer one, and rapid saves collapse into the latest.
  // `after` runs once the write is on disk (used to delete an old copy only then).
  function writeFile(path, text, after) { enqueue(path, { text: text, after: after }) }
  function removeFile(path) { enqueue(path, { remove: true }) }
  // Deletes an old copy unless a tab has since taken that name (two notes swapping titles).
  function removeIfUnused(path) {
    if (!tabs.some(function(t) { return pathOf(t.file) === path })) removeFile(path)
  }

  function enqueue(path, op) {
    var q = writeQueue[path]
    if (!q) { q = { busy: false, next: null }; writeQueue[path] = q }
    q.next = op
    if (!q.busy) pump(path)
  }

  function pump(path) {
    var q = writeQueue[path]
    var op = q.next
    if (!op) {
      delete writeQueue[path]
      pendingWrites = Object.keys(writeQueue).length
      return
    }
    q.next = null
    q.busy = true
    pendingWrites = Object.keys(writeQueue).length
    var done = function() { q.busy = false; pump(path) }
    if (op.remove) {
      var rm = rmComp.createObject(root, { command: ["rm", "-f", "--", path] })
      rm.exited.connect(function() { rm.destroy(); done() })
      rm.running = true
      return
    }
    var fv = writerComp.createObject(root, { path: path })
    fv.saved.connect(function() { fv.destroy(); clearFailure(path); if (op.after) op.after(); done() })
    fv.saveFailed.connect(function(error) {
      fv.destroy()
      failedOps[path] = op
      failedCount = Object.keys(failedOps).length
      saveError = strings.t("saveError").arg(path)
      done()
    })
    fv.setText(op.text)
  }

  // A write that failed (a full disk, a folder without permission) stays on
  // screen and is tried again every few seconds until it goes through. A newer
  // write to the same file replaces it; one for a note renamed or closed since
  // is dropped (the note's current text is written under its current name).
  property var failedOps: ({})        // path -> the last write that failed there
  property int failedCount: 0
  function clearFailure(path) {
    if (!failedOps[path]) return
    delete failedOps[path]
    failedCount = Object.keys(failedOps).length
    if (failedCount === 0) saveError = ""
  }
  function retryFailed() {
    for (var path in failedOps) {
      var inNotes = path.indexOf(textDir + "/") === 0 || path.indexOf(drawDir + "/") === 0
      if (inNotes && !tabs.some(function(t) { return pathOf(t.file) === path })) clearFailure(path)
      else if (!writeQueue[path]) enqueue(path, failedOps[path])
    }
  }
  Timer { interval: 5000; repeat: true; running: root.failedCount > 0; onTriggered: root.retryFailed() }

  Component { id: rmComp; Process {} }

  // ---- Markdown ------------------------------------------------------------
  // The editor writes Markdown one block at a time: Qt's own writer drops empty
  // paragraphs, so a blank line is saved as "&nbsp;" and survives a reload.
  TextEdit { id: conv; visible: false; textFormat: TextEdit.RichText; font.family: "sans-serif"; baseUrl: "file://" + root.textDir + "/" }

  // Fonts come from the editor, never from the document: a font name left in
  // the HTML would show the wrong font, or make the writer emit code spans.
  function cleanHtml(html) { return html.replace(/<body[^>]*>/, "<body>").replace(/font-family:[^;"]*;?/g, "") }

  // Qt draws links dark blue; show them in the theme accent instead (Markdown doesn't keep colours).
  function themeLinks(html) { return html.replace(/(<a [^>]*>\s*<span style="[^"]*?)color:#[0-9a-fA-F]{6}/g, "$1color:" + Color.accent) }

  function markdownToHtml(md) {
    conv.textFormat = TextEdit.MarkdownText
    conv.text = Names.wikiToLinks(md)   // [[Name]] becomes a note: link
    conv.textFormat = TextEdit.RichText
    var html = Names.localImagesOnly(cleanHtml(conv.text))
    conv.text = ""
    // A width saved in the alt text, ![image|300](…), becomes the image's width again.
    return html.replace(/<img [^>]*>/g, function(tag) {
      var m = tag.match(/alt="[^"]*\|(\d+)"/)
      return m && !/ width=/.test(tag) ? tag.replace("<img ", '<img width="' + m[1] + '" ') : tag
    })
  }

  // ---- Image size (Ctrl+= / − / 0, or the bar's − / + with the cursor beside an image) ----
  Image { id: imageProbe; visible: false; asynchronous: false; cache: false }

  function naturalWidth(src) {
    imageProbe.source = editor.baseUrl + src
    var w = imageProbe.sourceSize.width
    imageProbe.source = ""
    return w > 0 ? w : 600
  }

  function imageTag(src, width) {
    return '<img src="' + Names.escapeHtml(src) + '" alt="image|' + width + '" width="' + width + '" />'
  }

  // The image right after the cursor, or right before it; -1 if neither.
  function imageAtCursor() {
    var pos = editor.cursorPosition
    if (editor.getText(pos, pos + 1) === "\ufffc") return pos
    if (pos > 0 && editor.getText(pos - 1, pos) === "\ufffc") return pos - 1
    return -1
  }

  // natural = false keeps it free of the image probe, for use in bindings (width 0 = not set).
  function imageInfo(i, natural) {
    var tag = (editor.getFormattedText(i, i + 1).match(/<img [^>]*>/) || [""])[0]
    var src = (tag.match(/src="([^"]*)"/) || [])[1]
    if (!src) return null
    var w = (tag.match(/width="(\d+)/) || [])[1]
    return { src: src.replace(/&amp;/g, "&"), width: w ? Number(w) : natural === false ? 0 : naturalWidth(src) }
  }

  // The width shown on the bar while the cursor is beside an image: -1 none, 0 its own size.
  readonly property int cursorImageWidth: {
    revision; editor.cursorPosition
    var i = drawing ? -1 : imageAtCursor()
    var info = i >= 0 ? imageInfo(i, false) : null
    return info ? info.width : -1
  }

  // dir: +1 bigger, -1 smaller, 0 back to the starting size (its own, at most 600px). Returns false when there's no image.
  function resizeImage(dir) {
    var i = imageAtCursor()
    var info = i >= 0 ? imageInfo(i) : null
    if (!info) return false
    var w = dir === 0 ? Math.min(600, naturalWidth(info.src)) : Math.round(info.width * (dir > 0 ? 1.2 : 1 / 1.2))
    w = Math.max(40, Math.min(2400, w))
    var after = editor.cursorPosition > i
    editor.remove(i, i + 1)
    editor.insert(i, imageTag(info.src, w))
    editor.cursorPosition = after ? i + 1 : i
    markEdited()
    return true
  }

  function sizeStep(dir) {
    if (resizeImage(dir)) return
    if (dir === 0) setSetting("fontSize", defaults.fontSize)
    else setFontSize(settings.fontSize + dir)
  }

  function serialize() {
    conv.textFormat = TextEdit.RichText
    conv.text = Names.protectLiterals(cleanHtml(editor.text))
    conv.textFormat = TextEdit.MarkdownText
    var plain = conv.getText(0, conv.length), out = [], start = 0
    var blocks = plain.split(" ")
    for (var i = 0; i < blocks.length; i++) {
      var end = start + blocks[i].length
      out.push(blocks[i].replace(/ /g, "").trim() === "" ? "&nbsp;" : conv.getFormattedText(start, end).replace(/\s+$/, ""))
      start = end + 1
    }
    conv.textFormat = TextEdit.RichText
    conv.text = ""
    while (out.length && out[out.length - 1] === "&nbsp;") out.pop()
    return out.length ? Names.linksToWiki(Names.restoreLiterals(out.join("\n\n"))) + "\n" : ""
  }

  // First line of a note as plain text, for tab titles and file names.
  function firstLine(index) {
    revision // dependency
    var tab = tabs[index]
    if (!tab || isDraw(tab)) return ""
    if (index === current && loaded) {
      var blocks = editor.getText(0, Math.min(editor.length, 400)).split(" ")
      for (var b = 0; b < blocks.length; b++) {
        var t = blocks[b].replace(/[ ￼]/g, "").trim()
        if (t) return t
      }
      return ""
    }
    return Names.markdownFirstLine(tab.md ? tab.text : Names.plainToMarkdown(tab.text))
  }

  // The file is named after the note's first line, made safe and short.
  function baseName(line) { return Names.baseName(line, strings.t("untitled")) }

  // Canvases are named "Canvas", "Canvas 2"… once, and keep that name.
  function makeTab(text, draw) {
    var tab = { file: "", text: text || "", cursor: 0, dirty: !!text, onDisk: false, md: true }
    tab.file = draw ? Names.uniqueName(strings.t("drawing"), -1, tabs, ".svg")
                    : Names.uniqueName(baseName(Names.markdownFirstLine(tab.text)), -1, tabs)
    return tab
  }

  // Settings come from a file on disk and some end up in Lua and font sizes,
  // so every number is checked to be finite and in range.
  readonly property var limits: ({ fontSize: [10, 40], opacity: [0.1, 1], radius: [0, 40], x: [-1, 100000], y: [-1, 100000], w: [360, 10000], h: [220, 10000], lastClean: [0, 1e14] })
  function sanitizeSettings(raw) {
    var s = {}
    for (var k in defaults) {
      var v = raw ? raw[k] : undefined
      if (typeof v !== typeof defaults[k] || (typeof v === "number" && !isFinite(v))) v = defaults[k]
      if (limits[k]) v = Math.round(Math.max(limits[k][0], Math.min(limits[k][1], v)) * 100) / 100
      s[k] = v
    }
    if (["auto", "dark", "light"].indexOf(s.theme) < 0) s.theme = "auto"
    if (!/^#[0-9a-fA-F]{6}$/.test(s.penCustom)) s.penCustom = ""
    return s
  }

  // The folder must exist before anything is read or written; then list the
  // notes on disk so none is lost if the index is missing or out of date.
  // Notes from before the Notes/ and Canvases/ folders move in once; -n never
  // overwrites, so a clashing name stays where it was.
  Process {
    command: ["sh", "-c", 'mkdir -p "$1" && cd "$1" || exit 1; mkdir -p Notes Canvases .trash || exit 1\n'
      + 'for f in *.md; do [ -f "$f" ] && mv -n -- "$f" Notes/; done\n'
      + 'for f in *.svg; do [ -f "$f" ] && mv -n -- "$f" Canvases/; done\n'
      + 'if [ -d images ]; then mkdir -p Notes/images; for f in images/*; do [ -e "$f" ] && mv -n -- "$f" Notes/images/; done; rmdir images 2>/dev/null; fi\n'
      + 'exit 0', "sh", root.notesDir]
    running: true
    onExited: listProc.running = true
  }
  Process {
    id: listProc
    command: ["find", root.textDir, root.drawDir, "-maxdepth", "1", "-type", "f", "(", "-name", "*.md", "-o", "-name", "*.svg", ")", "-printf", "%f\\n"]
    stdout: StdioCollector { id: listOut }
    onExited: root.load(listOut.text.split("\n").filter(function(f) { return f !== "" }).sort())
  }

  function load(filesOnDisk) {
    var raw = readFile(indexPath)
    var parsed = null, list = [], seen = {}, onDisk = {}
    for (var d = 0; d < filesOnDisk.length; d++) onDisk[filesOnDisk[d]] = true
    if (raw.trim() !== "") {
      try { parsed = JSON.parse(raw) } catch (e) {
        // The index is only order and settings; keep a copy and rebuild it.
        writeFile(indexPath + ".corrupt-" + Date.now(), raw)
      }
    }
    var add = function(file, cursor, md, view) {
      // Only plain names inside the folder; never follow a path out of it.
      if (!file || file.indexOf("/") >= 0 || seen[file]) return
      seen[file] = true
      var text = readFile(pathOf(file))
      list.push({ file: file, text: text, diskText: text, cursor: cursor | 0, dirty: false, onDisk: !!onDisk[file], md: md,
                  view: view ? Ink.sanitizeView(view, minZoom, maxZoom) : undefined })
    }
    // Notes listed without `md` were saved before formatting existed: plain text.
    if (parsed && Array.isArray(parsed.tabs))
      for (var i = 0; i < parsed.tabs.length; i++) if (parsed.tabs[i]) add(String(parsed.tabs[i].file || ""), parsed.tabs[i].cursor, parsed.tabs[i].md === true, parsed.tabs[i].view)
    // Notes on disk the index doesn't list (index lost, or a file dropped in) still open as tabs.
    for (var k = 0; k < filesOnDisk.length; k++) add(filesOnDisk[k], 0, true)

    // First run only (no index, no notes yet): bring over the old single-file store.
    var firstUse = !parsed && list.length === 0
    if (firstUse) {
      try {
        var legacy = JSON.parse(readFile(legacyPath))
        for (var j = 0; legacy && Array.isArray(legacy.tabs) && j < legacy.tabs.length; j++) {
          var text = String((legacy.tabs[j] && legacy.tabs[j].text) || "")
          if (text) list.push({ file: "note-migrated-" + (j + 1) + ".md", text: text, cursor: 0, dirty: true, onDisk: false, md: false })
        }
        parsed = { current: legacy.current, settings: legacy.settings }
      } catch (e) {}
    }
    // Someone new (nothing came over from the old store either) sees the tour on first open.
    if (firstUse && list.length === 0) showTour()
    if (list.length === 0) list.push(makeTab(""))
    tabs = list
    current = Math.max(0, Math.min(list.length - 1, (parsed && parsed.current) | 0))
    settings = sanitizeSettings(parsed && parsed.settings)
    loaded = true
    showCurrent()
    save()
    maybeAutoClean()
    var waiting = pendingCaptures
    pendingCaptures = []
    for (var c = 0; c < waiting.length; c++) capture(waiting[c])
    if (pendingOpen) { var po = pendingOpen; pendingOpen = null; applyOpenOptions(po) }
    publish()
  }

  // ---- Editing a note by its Markdown paragraphs ----------------------------
  // serialize() writes one Markdown paragraph per editor block, so block n of
  // the editor is paragraph n of the Markdown: checklists and reminder marks are
  // changed there, then the note is shown again with the cursor where it was.
  function blockRange(pos) {
    var plain = editor.getText(0, editor.length)
    var start = pos > 0 ? plain.lastIndexOf("\u2029", pos - 1) + 1 : 0, end = plain.indexOf("\u2029", pos)
    return { start: start, end: end < 0 ? plain.length : end, index: plain.slice(0, start).split("\u2029").length - 1, text: plain.slice(start, end < 0 ? plain.length : end) }
  }
  function editBlock(pos, change) {
    if (drawing) return
    var b = blockRange(pos), cursor = editor.cursorPosition
    var md = serialize().replace(/\n$/, ""), blocks = md === "" ? [] : md.split("\n\n")
    while (blocks.length <= b.index) blocks.push("&nbsp;")
    // A code block can flatten into fewer paragraphs until the note is reopened:
    // then the paragraph wouldn't be the cursor's line, so change nothing.
    var same = function(md) { return Names.markdownFirstLine(md).replace(/^\[[ xX]\]\s*/, "").replace(/^\u23f0\s*/, "").replace(/\s+/g, " ").trim() }
    var here = b.text.replace(/[\ufffc\u2028]/g, " ").replace(/^\u23f0\s*/, "").replace(/\s+/g, " ").trim()
    if (here !== "" && same(blocks[b.index]) !== here) { showNotice(strings.t("edit.mismatch")); return }
    blocks[b.index] = change(blocks[b.index])
    var tab = tabs[current]
    tab.text = blocks.join("\n\n") + "\n"
    tab.dirty = true
    editorDirty = false
    tab.cursor = cursor
    showCurrent()
    scheduleSave()
  }
  // Ctrl+Enter, or a click on the box: make the line a checklist item, or tick / untick it.
  function toggleChecklist(pos) { editBlock(pos === undefined ? editor.cursorPosition : pos, Names.toggleChecklist) }

  // Ctrl+R: an Omarchy reminder from the current line ("call dentist @15:00",
  // "check oven in 25m"); the line gets a ⏰ mark.
  function remindLine() {
    if (drawing) return
    var b = blockRange(editor.cursorPosition)
    var r = Names.parseReminder(b.text, new Date())
    if (!r) { showNotice(strings.t("remind.how")); return }
    Quickshell.execDetached(["omarchy-reminder", String(r.minutes), r.message])
    var when = r.at ? r.at.toLocaleTimeString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat) : ""
    showNotice(strings.t("remind.set").arg(when))
    if (b.text.indexOf("\u23f0") < 0)
      editBlock(editor.cursorPosition, function(md) { return /^\s*[-*] \[[ xX]\] /.test(md) ? md.replace(/^(\s*[-*] \[[ xX]\] )/, "$1\u23f0 ") : "\u23f0 " + md.replace(/^&nbsp;$/, "") })
  }

  // Ctrl+Shift+O with the cursor beside a picture: its text, read by tesseract,
  // goes in below it (OMARCHY_OCR_LANGS picks the languages, as Omarchy's own OCR).
  property int ocrAt: -1
  function readImageText() {
    var i = drawing ? -1 : imageAtCursor()
    var info = i >= 0 ? imageInfo(i, false) : null
    if (!info) { showNotice(strings.t("ocr.how")); return }
    var src = info.src
    try { src = decodeURI(src) } catch (e) {}
    if (!/^images\/[^\/]+$/.test(src)) { showNotice(strings.t("ocr.how")); return }
    if (ocrProc.running) return
    ocrAt = i + 1
    ocrTab = tabs[current]
    showNotice(strings.t("ocr.reading"))
    ocrProc.command = ["tesseract", textDir + "/" + src, "-", "-l", Quickshell.env("OMARCHY_OCR_LANGS") || "eng"]
    ocrProc.running = true
  }
  property var ocrTab: null
  Process {
    id: ocrProc
    stdout: StdioCollector { id: ocrOut }
    onExited: function(code) {
      if (root.tabs[root.current] !== root.ocrTab) return
      var text = ocrOut.text.replace(/\f/g, "").replace(/\n{3,}/g, "\n\n").trim().slice(0, 20000)
      if (code !== 0 || !text) { root.showNotice(strings.t("ocr.none")); return }
      var html = text.split("\n").map(function(l) { return Names.escapeHtml(l) }).join("<br>")
      editor.insert(Math.min(root.ocrAt, editor.length), "\u2029" + html)
      root.notice = ""
    }
  }

  // ---- Links between notes ----------------------------------------------------
  // [[Name]] links to the note whose first line is Name (Ctrl+click opens it,
  // and makes it if there is none). Renaming a note by its first line doesn't
  // update links to it.
  function openNoteByName(name) {
    name = String(name).trim()
    if (!name) return
    var lower = name.toLowerCase()
    for (var i = 0; i < tabs.length; i++)
      if (!isDraw(tabs[i]) && firstLine(i).toLowerCase() === lower) { selectTab(i); focusMain(); return }
    var path = textDir + "/" + baseName(name) + ".md", text = readFile(path)
    if (text !== "" && Names.markdownFirstLine(text).toLowerCase() === lower) { openEntry({ path: path, trashed: false, tabIndex: -1 }); return }
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    tabs = tabs.concat([makeTab(Names.plainToMarkdown(name))])
    current = tabs.length - 1
    showCurrent()
    scheduleSave()
    focusMain()
  }

  // ---- Daily note -----------------------------------------------------------
  // {"daily":true}: opens the note titled with today's date (yyyy-MM-dd), making it if needed.
  function openDaily() { openNoteByName(Qt.formatDate(new Date(), "yyyy-MM-dd")) }

  // ---- Note history -----------------------------------------------------------
  // A copy of a note is kept in .history/<file>/ at most every 5 minutes as it
  // is saved; "History of this note" in Settings lists them and puts one back
  // (the current text is kept as a copy first). Copies older than 30 days go
  // with the cleanup.
  readonly property string historyDir: notesDir + "/.history"
  property var lastSnapshot: ({})
  function snapshot(file, text, force) {
    if (!text || !text.trim()) return
    var now = Date.now()
    if (!force && now - (lastSnapshot[file] || 0) < 5 * 60 * 1000) return
    lastSnapshot[file] = now
    writeFile(historyDir + "/" + file + "/" + Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss") + file.replace(/^.*(\.\w+)$/, "$1"), text)
  }
  property var historyEntries: []
  function showHistory() {
    settingsOpen = false
    historyEntries = []
    modal = "history"
    historyProc.command = ["find", historyDir + "/" + tabs[current].file, "-maxdepth", "1", "-type", "f", "-printf", "%f\\n"]
    historyProc.running = true
  }
  Process {
    id: historyProc
    stdout: StdioCollector {
      onStreamFinished: {
        var names = text.split("\n").filter(function(n) { return /^\d{8}-\d{6}\.\w+$/.test(n) }).sort().reverse()
        root.historyEntries = names.map(function(n) {
          var d = new Date(Number(n.slice(0, 4)), Number(n.slice(4, 6)) - 1, Number(n.slice(6, 8)), Number(n.slice(9, 11)), Number(n.slice(11, 13)), Number(n.slice(13, 15)))
          return { name: d.toLocaleString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat), path: root.historyDir + "/" + root.tabs[root.current].file + "/" + n }
        })
      }
    }
  }
  function restoreSnapshot(path) {
    var text = readFile(path)
    modal = ""
    if (!text) return
    syncCurrent()
    var tab = tabs[current]
    snapshot(tab.file, tab.text, true)
    tab.text = text
    tab.dirty = true
    tab.strokes = undefined
    tab.cursor = 0
    showCurrent()
    scheduleSave()
    focusMain()
  }

  // ---- Tabs: move with Ctrl+Shift+Left / Right ------------------------------------
  function moveTab(dir) {
    var to = current + dir
    if (to < 0 || to >= tabs.length) return
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    var next = tabs.slice(), t = next[current]
    next[current] = next[to]
    next[to] = t
    tabs = next
    current = to
    revision++
    scheduleSave()
  }

  // ---- Word count (Preferences, off by default) ------------------------------
  property string countText: ""
  Timer {
    id: countTimer
    interval: 400
    onTriggered: {
      var plain = root.drawing ? "" : editor.getText(0, editor.length).replace(/\ufffc/g, "")
      var words = plain.split(/\s+/).filter(function(w) { return w !== "" }).length
      root.countText = strings.tn("count.words", words).arg(Commons.I18n.formatNumber(words))
    }
  }

  // ---- Find (Ctrl+F) and replace (Ctrl+H) in the open note -------------------
  // Matches are counted in the editor's plain text, which lines up one to one
  // with document positions. The match stays selected (persistentSelection)
  // while typing in the find field.
  property bool findOpen: false
  property bool replaceOpen: false
  property string findQuery: ""
  property string replaceWith: ""
  property var findHits: []          // start offsets of the matches
  property int findIndex: -1

  function openFind(withReplace) {
    if (drawing) return
    var sel = editor.selectedText
    if (sel && sel.indexOf("\u2029") < 0 && sel.length <= 200) findQuery = sel
    findOpen = true
    if (withReplace) replaceOpen = true
    Qt.callLater(function() { findInput.focusInput(); findInput.selectAll() })
    runFind(0)
  }

  function closeFind() {
    if (!findOpen) return
    findOpen = false
    replaceOpen = false
    findHits = []
    findIndex = -1
    focusMain()
  }

  // step 0: the match at or after the cursor; 1 / -1: the next / previous one (wrapping).
  function runFind(step) {
    var hits = Names.findAll(editor.getText(0, editor.length), findQuery)
    findHits = hits
    if (!hits.length) { findIndex = -1; return }
    var start = editor.selectionStart, i = -1, k
    if (step < 0) { for (k = hits.length - 1; k >= 0; k--) if (hits[k] < start) { i = k; break } if (i < 0) i = hits.length - 1 }
    else { for (k = 0; k < hits.length; k++) if (step === 0 ? hits[k] >= start : hits[k] > start) { i = k; break } if (i < 0) i = 0 }
    findIndex = i
    editor.select(hits[i], hits[i] + findQuery.length)
  }

  // The editor reads inserted text as HTML: escape it, and keep runs of spaces.
  function insertPlain(start, end, text) {
    editor.remove(start, end)
    if (text) editor.insert(start, Names.escapeHtml(text).replace(/ (?= )/g, "&nbsp;"))
  }

  function replaceOne() {
    var start = editor.selectionStart, end = editor.selectionEnd
    if (!findQuery || editor.getText(start, end).toLowerCase() !== findQuery.toLowerCase()) { runFind(0); return }
    insertPlain(start, end, replaceWith)
    editor.cursorPosition = start + replaceWith.length
    runFind(0)
  }

  function replaceAll() {
    if (!findQuery) return
    var hits = Names.findAll(editor.getText(0, editor.length), findQuery)
    for (var i = hits.length - 1; i >= 0; i--) insertPlain(hits[i], hits[i] + findQuery.length, replaceWith)
    runFind(0)
  }
  onCurrentChanged: closeFind()

  // ---- Capture without opening the window -----------------------------------
  //   omarchy-shell io.github.carlthegreatt.omanotes append "some text"
  // adds the text, with the time, to the Inbox note (made on first use) and
  // saves it. The window stays as it is, so scripts and keybindings can send
  // the clipboard, a selection or a thought straight in. The text is treated as
  // plain text: anything that looks like formatting or markup is escaped.
  property var pendingCaptures: []    // arrived before the notes were loaded
  ShellIpc {
    target: "io.github.carlthegreatt.omanotes"
    function append(text: string): string { return root.capture(text) }
  }

  function capture(text) {
    text = String(text === undefined || text === null ? "" : text)
      .replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "").slice(0, 20000)
    if (text.trim() === "") return "nothing to add"
    if (!loaded) { pendingCaptures = pendingCaptures.concat([text]); return "queued" }
    var name = strings.t("inbox"), index = -1
    for (var i = 0; i < tabs.length; i++)
      if (!isDraw(tabs[i]) && firstLine(i).toLowerCase() === name.toLowerCase()) { index = i; break }
    var stamp = new Date().toLocaleString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat)
    var entry = Names.plainToMarkdown(stamp + "  " + text)
    if (index < 0) {
      tabs = tabs.concat([makeTab(Names.plainToMarkdown(name) + "\n" + entry)])
    } else {
      checkDisk(index)                      // take a change made elsewhere first, if the tab is clean
      if (index === current) syncCurrent()
      var tab = tabs[index]
      if (!tab.md) { tab.text = Names.plainToMarkdown(tab.text); tab.md = true }
      tab.text = tab.text.replace(/\s*$/, "") + "\n\n" + entry
      tab.dirty = true
      if (index === current) { tab.cursor = editor.cursorPosition; showCurrent() }
    }
    revision++
    scheduleSave()
    return "added to " + name
  }

  // ---- Notes changed by another app ----------------------------------------
  // Each tab remembers the text it last read from or wrote to its file
  // (diskText). Before writing, and every couple of seconds while the window is
  // open, the file is compared with it: a tab with nothing unsaved takes the new
  // version; one with unsaved edits keeps both and asks (tab.conflict holds the
  // other version). A missing file is left alone: saving recreates it.
  function diskChanged(tab) {
    if (!tab || !tab.onDisk) return false
    var path = pathOf(tab.file)
    if (writeQueue[path] || failedOps[path]) return false   // our own write is still on its way
    var disk = readFile(path)
    return disk !== "" && disk !== tab.diskText ? disk : false
  }

  function checkDisk(index) {
    var tab = tabs[index]
    if (!tab || tab.conflict) return
    var disk = diskChanged(tab)
    if (disk === false) return
    if (index === current && editorDirty) syncCurrent()   // fold in what's typed but not yet saved
    if (disk === tab.text) { tab.diskText = disk; return }
    if (tab.dirty) { startConflict(tab, disk); return }
    tab.text = disk
    tab.diskText = disk
    tab.md = true
    tab.strokes = undefined
    if (index === current) { tab.cursor = editor.cursorPosition; showCurrent() }
    else revision++
  }
  // Unsaved edits now differ from the file: keep both. The unsaved version is
  // also copied to the trash at once, so a restart or crash before the choice
  // loses nothing.
  function startConflict(tab, theirs) {
    tab.conflict = theirs
    writeFile(trashName(tab.file, "-unsaved"), tab.text)
    revision++
  }

  function checkAllDisks() { for (var i = 0; i < tabs.length; i++) checkDisk(i) }
  Timer { interval: 2000; repeat: true; running: root.opened && root.loaded; onTriggered: root.checkDisk(root.current) }

  function trashName(file, extra) {
    return trashDir + "/" + file.replace(/(\.\w+)$/, " ~" + Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss") + (extra || "") + "$1")
  }

  // The choice on a conflict: keep one version as the note; the other is in the
  // trash (the notes list can bring it back), so neither is lost.
  function resolveConflict(keepMine) {
    var tab = tabs[current]
    if (!tab || !tab.conflict) return
    syncCurrent()
    var theirs = tab.conflict
    if (keepMine) writeFile(trashName(tab.file), theirs)   // the unsaved version went to the trash when this began
    tab.conflict = ""
    if (keepMine) {
      tab.diskText = theirs
      tab.dirty = true
      revision++
      scheduleSave()
    } else {
      tab.text = theirs
      tab.diskText = theirs
      tab.dirty = false
      tab.md = true
      tab.strokes = undefined
      tab.cursor = editor.cursorPosition
      showCurrent()
    }
  }

  // A file name for tab `skip` that no other tab uses and no other file on disk
  // has: a note named like one that is closed or was dropped into the folder
  // gets "Name 2" instead of writing over it. A tab keeps its own file.
  function freeName(base, skip, ext) {
    for (var n = 1; n < 1000; n++) {
      var name = n === 1 ? base + ext : base + " " + n + ext, lower = name.toLowerCase()
      if (tabs[skip] && tabs[skip].onDisk && tabs[skip].file.toLowerCase() === lower) return tabs[skip].file
      var taken = tabs.some(function(t, i) { return i !== skip && t.file.toLowerCase() === lower })
      if (!taken && readFile(pathOf(name)) === "") return name
    }
    return Names.uniqueName(base, skip, tabs, ext)
  }

  // Copy the editor's Markdown into the current tab (only when it changed).
  function syncCurrent() {
    commitText()   // a text box being typed on a canvas goes to that canvas before anything else

    if (!loaded || !editorDirty || !tabs[current] || drawing) return
    editorDirty = false
    var md = serialize()
    if (md !== tabs[current].text) { tabs[current].text = md; tabs[current].dirty = true }
    tabs[current].md = true
  }

  function save() {
    saveTimer.stop()
    if (!loaded) return
    syncCurrent()
    var index = []
    var renamed = false
    for (var i = 0; i < tabs.length; i++) {
      var tab = tabs[i], old = null
      // Changed in another app since we last read or wrote it? Then don't write over it.
      if (tab.dirty && !tab.conflict) {
        var disk = diskChanged(tab)
        if (disk !== false) {
          if (disk === tab.text) { tab.diskText = disk; tab.dirty = false }
          else startConflict(tab, disk)
        }
      }
      var want = tab.conflict || (isDraw(tab) && tab.onDisk) ? tab.file
               : isDraw(tab) ? freeName(tab.file.replace(/( \d+)?\.svg$/i, ""), i, ".svg")
               : freeName(baseName(firstLine(i)), i, ".md")
      if (want !== tab.file) {
        // A rename that only changes letter case writes in place, so the old copy isn't deleted.
        if (tab.onDisk && want.toLowerCase() !== tab.file.toLowerCase()) old = pathOf(tab.file)
        if (tab.onDisk) tab.dirty = true
        tab.file = want
        renamed = true
      }
      if (tab.dirty && !tab.conflict) {
        writeFile(pathOf(tab.file), tab.text, (function(t, text, oldPath) {
          return function() { t.diskText = text; root.snapshot(t.file, text, false); if (oldPath) removeIfUnused(oldPath) }
        })(tab, tab.text, old))
        tab.dirty = false
        tab.onDisk = true
      }
      var entry = { file: tab.file, cursor: i === current ? editor.cursorPosition : tab.cursor, md: tab.md }
      if (isDraw(tab) && tab.view) entry.view = tab.view
      index.push(entry)
    }
    if (renamed) revision++
    writeFile(indexPath, JSON.stringify({ tabs: index, current: current, settings: settings }, null, 2) + "\n")
  }

  // Short enough that an unexpected power-off loses at most a few keystrokes.
  function scheduleSave() { saveTimer.restart() }
  Timer { id: saveTimer; interval: 300; onTriggered: root.save() }

  // ---- Tabs --------------------------------------------------------------
  function showCurrent() {
    var tab = tabs[current]
    if (isDraw(tab)) {
      if (!tab.strokes) tab.strokes = parseSvg(tab.text)
      strokes = tab.strokes
      var v = tab.view || { s: 1, x: 0, y: 0 }
      setView(v.s, v.x, v.y)
      undoStack = []; redoStack = []
      selectedImage = -1
      loadingText = true
      editor.text = ""
      loadingText = false
      editorDirty = false
      revision++
      return
    }
    if (!tab.md) {
      // First time a plain note is shown: convert it, and rewrite the file as Markdown.
      tab.text = Names.plainToMarkdown(tab.text)
      tab.md = true
      tab.dirty = true
      scheduleSave()
    }
    if (settings.wordCount) countTimer.restart()
    loadingText = true
    editor.text = themeLinks(markdownToHtml(tab.text))
    loadingText = false
    editorDirty = false
    editor.cursorPosition = Math.min(tab.cursor, editor.length)
    revision++
  }

  function title(index) {
    var line = isDraw(tabs[index]) ? tabs[index].file.replace(/\.svg$/i, "") : firstLine(index)
    if (!line) return strings.t("untitled")
    return line.length > 20 ? line.slice(0, 19) + "…" : line
  }

  function selectTab(index) {
    if (index < 0 || index >= tabs.length || index === current) return
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    checkDisk(index)   // before it becomes current, so a reload keeps its own cursor
    current = index
    confirmCloseIndex = -1
    showCurrent()
    scheduleSave()
  }

  function newTab(draw) {
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    tabs = tabs.concat([makeTab("", draw)])
    current = tabs.length - 1
    showCurrent()
    scheduleSave()
    tabList.positionViewAtEnd()
  }

  // A tab with text needs a second click/press to close. Its file goes to
  // .trash rather than being deleted, and Ctrl+Shift+T brings it back.
  function closeTab(index) {
    syncCurrent()
    checkDisk(index)
    var tab = tabs[index]
    if (settings.confirmClose && tab.text.trim() !== "" && confirmCloseIndex !== index) {
      confirmCloseIndex = index
      return
    }
    confirmCloseIndex = -1
    // Write the latest text straight into .trash, then drop the original
    // (queued behind any write still in flight for it).
    tab.dirty = false
    var original = pathOf(tab.file)
    if (tab.conflict) writeFile(trashName(tab.file, "-other"), tab.conflict)   // the unsaved one is there already
    if (tab.text.trim() !== "") {
      writeFile(trashName(tab.file), tab.text, tab.onDisk ? function() { removeIfUnused(original) } : null)
      closedStack = closedStack.concat([{ text: tab.text, cursor: tab.cursor, draw: isDraw(tab) }])
    }
    var next = tabs.slice()
    next.splice(index, 1)
    if (next.length === 0) next.push(makeTab(""))
    var cur = current > index ? current - 1 : current
    tabs = next
    current = Math.min(cur, next.length - 1)
    // An empty note has no closed copy to wait for; drop its file now that the tab is gone.
    if (tab.onDisk && tab.text.trim() === "") removeIfUnused(original)
    showCurrent()
    scheduleSave()
  }

  function reopenTab() {
    if (closedStack.length === 0) return
    var stack = closedStack.slice()
    var last = stack.pop()
    closedStack = stack
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    var tab = makeTab(last.text, last.draw)
    tab.cursor = last.cursor
    tabs = tabs.concat([tab])
    current = tabs.length - 1
    showCurrent()
    scheduleSave()
  }

  // An empty tab switches between note and drawing; one with content keeps
  // it, and a new tab of the other kind opens instead.
  function toggleKind() {
    syncCurrent()
    var tab = tabs[current], draw = !isDraw(tab)
    if (tab.text.trim() !== "") newTab(draw)
    else {
      var next = tabs.slice()
      next[current] = makeTab("", draw)
      tabs = next
      if (tab.onDisk) removeIfUnused(pathOf(tab.file))
      showCurrent()
      scheduleSave()
    }
    Qt.callLater(focusMain)
  }

  // ---- Drawing -------------------------------------------------------------
  // A stroke is { c: "ink" | "accent" | "#rrggbb", w: width, pts: [x, y, …] }
  // in pad pixels; a picture is { img: "images/…", x, y, w, h } in the same list,
  // so strokes drawn after it go on top. Ink and accent follow the current theme; the other pen
  // colours are fixed, chosen to read on dark and light backgrounds.
  property var strokes: []
  property var undoStack: []
  property var redoStack: []
  property string drawTool: "pen"   // or "eraser"
  property string drawColor: "ink"
  property bool paletteOpen: false
  readonly property var penColors: ["ink", "accent", "#e06c75", "#e5a05b", "#e5c07b", "#98c379", "#61afef", "#c678dd"]
  property int drawWidth: 3
  property var liveStroke: null
  // Zoom and pan of the pad: screen = stroke point * viewScale + pan. Kept per
  // tab in the index; the saved strokes never change.
  property real viewScale: 1
  property real panX: 0
  property real panY: 0
  readonly property real minZoom: 0.25
  readonly property real maxZoom: 4

  function setView(scale, x, y) {
    viewScale = scale; panX = x; panY = y
    if (isDraw(tabs[current])) { tabs[current].view = { s: scale, x: x, y: y }; scheduleSave() }
  }
  function panBy(dx, dy) { setView(viewScale, panX + dx, panY + dy) }
  // Zooms by `factor`, keeping the pad point (x, y) under the pointer still.
  function zoomAt(x, y, factor) {
    var v = Ink.zoomView({ s: viewScale, x: panX, y: panY }, x, y, factor, minZoom, maxZoom)
    setView(v.s, v.x, v.y)
  }
  function zoomStep(dir) { zoomAt(pad.width / 2, pad.height / 2, dir > 0 ? 1.25 : 0.8) }
  function resetView() { setView(1, 0, 0) }
  property var gestureStart: null
  property int selectedImage: -1    // picture picked with the hand tool (Delete removes it)
  property var grab: null           // { i, mode: "move" | "resize", sx, sy, item } while dragging one

  function inkColors() { return { ink: String(root.fgColor), accent: String(Color.accent), bg: String(root.bgColor) } }
  function strokeColor(s) { return Ink.colorOf(s, inkColors()) }
  function svgText(list) { return Ink.svgText(list, inkColors()) }
  function parseSvg(text) { return Ink.parseSvg(text) }

  function setStrokes(next) {
    strokes = next
    var tab = tabs[current]
    tab.strokes = next
    tab.text = svgText(next)
    tab.dirty = true
    if (confirmCloseIndex === current) confirmCloseIndex = -1
    scheduleSave()
  }

  function pushUndo(before) { undoStack = undoStack.concat([before]).slice(-100); redoStack = [] }
  function undoDraw() { if (!undoStack.length) return; selectedImage = -1; redoStack = redoStack.concat([strokes]); setStrokes(undoStack[undoStack.length - 1]); undoStack = undoStack.slice(0, -1) }
  function redoDraw() { if (!redoStack.length) return; selectedImage = -1; undoStack = undoStack.concat([strokes]); setStrokes(redoStack[redoStack.length - 1]); redoStack = redoStack.slice(0, -1) }
  function clearDrawing() { if (!strokes.length) return; selectedImage = -1; pushUndo(strokes); setStrokes([]) }

  // pressure: 0–1 from a pen, undefined from a mouse.
  function penDown(x, y, pressure) {
    gestureStart = strokes
    liveStroke = null
    paletteOpen = false
    selectedImage = -1
    if (drawTool === "eraser") { eraseAt(x, y); return }
    if (drawTool !== "pen" && drawTool !== "marker") return
    x = Math.round(x * 10) / 10; y = Math.round(y * 10) / 10
    liveStroke = { c: drawColor, w: drawWidth, pts: [x, y, x, y] } // a tap leaves a dot
    if (drawTool === "marker") { liveStroke.w = Ink.highlightWidth; liveStroke.hl = true }
    else if (pressure !== undefined) liveStroke.pr = [Math.round(pressure * 100) / 100, Math.round(pressure * 100) / 100]
    snapTimer.restart()
    live.requestPaint()
  }

  // Hold still at the end of a stroke and a rough line, box or ellipse snaps clean.
  Timer {
    id: snapTimer
    interval: 550
    onTriggered: {
      var s = root.liveStroke
      if (!s || s.snapped || !padMouse.pressed) return
      var shape = Ink.recognize(s.pts)
      if (!shape) return
      s.pts = shape
      delete s.pr
      s.snapped = true
      live.requestPaint()
    }
  }

  function penMove(x, y, pressure) {
    if (drawTool === "eraser") { eraseAt(x, y); return }
    if (!liveStroke || liveStroke.snapped) return
    var p = liveStroke.pts
    if (Math.abs(x - p[p.length - 2]) + Math.abs(y - p[p.length - 1]) < 1.5 / viewScale) return
    p.push(Math.round(x * 10) / 10, Math.round(y * 10) / 10)
    if (liveStroke.pr) liveStroke.pr.push(Math.round((pressure === undefined ? 1 : pressure) * 100) / 100)
    snapTimer.restart()
    live.requestPaint()
  }

  function penUp() {
    if (!gestureStart) return
    // The live copy stays on screen until the pad has painted the stroke.
    if (liveStroke) {
      snapTimer.stop()
      if (liveStroke.snapped) delete liveStroke.snapped
      else if (!liveStroke.pr) {
        // Fewer points for the same line: smaller files, same look. (A pen's
        // pressure changes along the line, so those points all stay.)
        liveStroke.pts = Ink.simplify(liveStroke.pts, undefined, 0.35).pts
      }
      pushUndo(strokes)
      setStrokes(strokes.concat([liveStroke]))
    }
    else if (gestureStart && strokes !== gestureStart) pushUndo(gestureStart)
    gestureStart = null
  }

  // The eraser removes whole strokes it touches.
  function eraseAt(x, y) {
    var next = Ink.erase(strokes, x, y, viewScale)
    if (next !== strokes) setStrokes(next)
  }

  function imageUrl(src) { return "file://" + drawDir + "/" + src }

  function paintStroke(ctx, s) {
    if (typeof s.txt === "string") {
      ctx.fillStyle = strokeColor(s)
      ctx.font = s.size + "px monospace"
      ctx.fillText(s.txt, s.x, s.y + s.size)
      return
    }
    if (s.img) {
      // Canvas draws a picture only once it's loaded; onImageLoaded repaints.
      if (inkCanvas.isImageLoaded(imageUrl(s.img))) ctx.drawImage(imageUrl(s.img), s.x, s.y, s.w, s.h)
      else inkCanvas.loadImage(imageUrl(s.img))
      return
    }
    // Canvas skips zero-length lines, so a tap is drawn as a round dot.
    if (s.pts.length === 4 && s.pts[0] === s.pts[2] && s.pts[1] === s.pts[3]) {
      ctx.fillStyle = strokeColor(s)
      ctx.beginPath()
      ctx.arc(s.pts[0], s.pts[1], s.w / 2, 0, 2 * Math.PI)
      ctx.fill()
      return
    }
    ctx.strokeStyle = strokeColor(s)
    if (s.pr) {
      // Pen pressure: each segment gets its own width.
      for (var k = 2; k < s.pts.length; k += 2) {
        ctx.lineWidth = s.w * Ink.pressureScale(s.pr[k / 2])
        ctx.beginPath()
        ctx.moveTo(s.pts[k - 2], s.pts[k - 1])
        ctx.lineTo(s.pts[k], s.pts[k + 1])
        ctx.stroke()
      }
      return
    }
    ctx.lineWidth = s.w
    ctx.beginPath()
    ctx.moveTo(s.pts[0], s.pts[1])
    for (var i = 2; i < s.pts.length; i += 2) ctx.lineTo(s.pts[i], s.pts[i + 1])
    ctx.stroke()
  }

  // ---- Pictures on a canvas: placed by paste or the image button; the hand
  // tool moves one, drags its bottom-right corner to resize, Delete removes it.
  function addCanvasImage(src) {
    imageProbe.source = imageUrl(src)
    var nw = imageProbe.sourceSize.width || 400, nh = imageProbe.sourceSize.height || 300
    imageProbe.source = ""
    var b = Ink.placeImage(nw, nh, pad.width, pad.height, { s: viewScale, x: panX, y: panY })
    pushUndo(strokes)
    setStrokes(strokes.concat([{ img: src, x: b.x, y: b.y, w: b.w, h: b.h }]))
    selectedImage = strokes.length - 1
    drawTool = "hand"
  }

  // World point (x, y): grab the top picture there. False if there is none.
  function handDown(x, y) {
    var hit = Ink.hitImage(strokes, x, y, viewScale)
    selectedImage = hit ? hit.i : -1
    grab = hit ? { i: hit.i, mode: hit.mode, sx: x, sy: y, item: strokes[hit.i] } : null
    if (hit) gestureStart = strokes
    return !!hit
  }

  function handMove(x, y) {
    if (!grab) return
    var next = strokes.slice()
    next[grab.i] = Ink.dragImage(grab.item, grab.mode, x - grab.sx, y - grab.sy)
    setStrokes(next)
  }

  function handUp() {
    if (grab && strokes !== gestureStart) pushUndo(gestureStart)
    grab = null
    gestureStart = null
  }

  // Pad input in screen coordinates. A pen's pressure comes from the stylus
  // handler; Qt also turns pen input into the mouse events that land here.
  property bool panning: false
  property real lastX: 0
  property real lastY: 0
  function padPress(x, y, button, pressure) {
    pad.forceActiveFocus()
    var wx = (x - panX) / viewScale, wy = (y - panY) / viewScale
    if (button === Qt.RightButton) setSetting("toolbar", true)
    else if (button === Qt.MiddleButton || (drawTool === "hand" && !handDown(wx, wy))) { panning = true; lastX = x; lastY = y }
    else if (drawTool === "text") startText(wx, wy)
    else if (drawTool !== "hand") penDown(wx, wy, pressure)
  }

  // The text tool: a click starts a text box there; Enter or a click elsewhere
  // puts it on the canvas, Esc drops it. The hand tool moves and resizes it.
  property var textDraft: null        // { x, y } in canvas units while typing
  function startText(x, y) {
    commitText()
    paletteOpen = false
    selectedImage = -1
    textDraft = { x: Math.round(x), y: Math.round(y - 10) }
    textInput.text = ""
    Qt.callLater(function() { textInput.forceActiveFocus() })
  }
  function commitText() {
    if (!textDraft) return
    var t = textInput.text.replace(/[\x00-\x1f\x7f]/g, "").trim().slice(0, 1000), at = textDraft
    textDraft = null
    if (!t) return
    pushUndo(strokes)
    setStrokes(strokes.concat([{ txt: t, x: at.x, y: at.y, size: 20, c: drawColor }]))
  }
  function cancelText() { textDraft = null; focusMain() }
  function padMove(x, y, leftDown, pressure) {
    if (panning) { panBy(x - lastX, y - lastY); lastX = x; lastY = y }
    else if (grab) handMove((x - panX) / viewScale, (y - panY) / viewScale)
    else if (leftDown) penMove((x - panX) / viewScale, (y - panY) / viewScale, pressure)
  }
  function padRelease(button) {
    if (panning) panning = false
    else if (grab) handUp()
    else if (button === Qt.LeftButton) penUp()
  }

  // Ctrl+F on a canvas: zoom and move so everything on it shows.
  function fitAll() { var v = Ink.fitView(Ink.bounds(strokes), pad.width, pad.height, minZoom, maxZoom); setView(v.s, v.x, v.y) }

  // Ctrl+Shift+C on a canvas: the canvas as a PNG on the clipboard, to paste in
  // a note (Ctrl+V there puts it in as a picture) or anywhere else.
  property var copyTab: null
  function copyCanvasImage() {
    if (!drawing || !strokes.length) { showNotice(strings.t("copy.empty")); return }
    copyTab = tabs[current]
    save()
    copyWait.start()
  }
  Timer {
    id: copyWait
    interval: 100
    repeat: true
    onTriggered: if (root.pendingWrites === 0 && !saveTimer.running) {
      stop()
      if (!root.copyTab) return
      copyProc.command = ["sh", "-c", 't=$(mktemp --suffix=.png) || exit 1; rsvg-convert "$1" -o "$t" && [ -s "$t" ] && wl-copy --type image/png < "$t"; r=$?; rm -f "$t"; exit $r',
                          "sh", root.pathOf(root.copyTab.file)]
      copyProc.running = true
    }
  }
  Process {
    id: copyProc
    onExited: function(code) { root.showNotice(code === 0 ? strings.t("copy.done") : strings.t("copy.failed")) }
  }

  function deleteSelectedImage() {
    var s = strokes[selectedImage]
    if (!s || (!s.img && typeof s.txt !== "string")) return
    var next = strokes.slice()
    next.splice(selectedImage, 1)
    pushUndo(strokes)
    setStrokes(next)
    selectedImage = -1
  }

  Component.onCompleted: {
    var sample = [{ c: "ink", w: 3, pts: [1, 2, 3.5, 4] }, { c: "accent", w: 8, pts: [5, 5, 5, 5] }, { c: "#61afef", w: 6, pts: [0, 0, 9, 9] }, { img: "images/a.png", x: -5, y: 2, w: 40, h: 30 }]
    console.assert(JSON.stringify(parseSvg(svgText(sample))) === JSON.stringify(sample), "omanotes: drawing save/load round trip failed")
  }

  // ---- Clean up (Settings) ---------------------------------------------------
  // Deletes closed notes and canvases older than 30 days, and pictures no note
  // or canvas (open, saved or closed) refers to. It waits until everything is
  // on disk, so a picture just pasted into a note counts as used.
  property bool cleanupConfirm: false
  property string cleanupResult: ""
  onSettingsOpenChanged: if (settingsOpen) readShortcut(); else { cleanupConfirm = false; cleanupResult = ""; keyCapture = false; keyStatus = "" }

  property bool cleanupQuiet: false  // the weekly run doesn't report in Settings
  function maybeAutoClean() {
    if (settings.autoClean && Date.now() - settings.lastClean > 7 * 24 * 3600 * 1000 && !cleanupProc.running && !cleanupWait.running) cleanUp(true)
  }

  function cleanUp(quiet) {
    cleanupQuiet = !!quiet
    setSetting("lastClean", Date.now())
    cleanupConfirm = false
    cleanupResult = quiet ? "" : strings.t("cleaning")
    save()
    cleanupWait.start()
  }
  Timer {
    id: cleanupWait
    interval: 100
    repeat: true
    onTriggered: if (root.pendingWrites === 0 && !saveTimer.running) { stop(); cleanupProc.running = true }
  }
  Process {
    id: cleanupProc
    command: ["sh", "-c", 'cd "$1" || exit 1\n'
      + 'n=$(find .trash -maxdepth 1 -type f -mtime +30 -print -delete | wc -l)\n'
      + '[ -d .history ] && n=$((n + $(find .history -type f -mtime +30 -print -delete | wc -l))) && find .history -mindepth 1 -type d -empty -delete\n'
      + 'for d in Notes Canvases; do\n'
      + '  for f in "$d"/images/*; do\n'
      + '    [ -f "$f" ] || continue\n'
      + '    grep -rqF --include="*.md" --include="*.svg" -- "images/${f##*/}" Notes Canvases .trash .history 2>/dev/null || { rm -f -- "$f" && n=$((n + 1)); }\n'
      + '  done\n'
      + 'done\n'
      + 'echo "$n"', "sh", root.notesDir]
    stdout: StdioCollector { id: cleanupOut }
    onExited: function(code) { var n = Number(cleanupOut.text.trim()) || 0
      if (root.cleanupQuiet) return
      root.cleanupResult = code === 0 ? strings.tn("cleaned", n).arg(Commons.I18n.formatNumber(n)) : strings.t("cleanupError") }
  }

  // ---- Notes list (Ctrl+O) ----------------------------------------------
  function showNotes() {
    settingsOpen = false
    syncCurrent()
    modal = "notes"
    noteEntries = []
    notesQuery = ""
    notesListProc.running = true
    Qt.callLater(function() { notesSearch.forceActiveFocus() })
  }

  Process {
    id: notesListProc
    command: ["find", root.textDir, root.drawDir, root.trashDir, "-maxdepth", "1", "-type", "f", "(", "-name", "*.md", "-o", "-name", "*.svg", ")", "-printf", "%T@\\t%h\\t%f\\n"]
    stdout: StdioCollector {
      onStreamFinished: {
        var rows = text.split("\n").filter(function(r) { return r !== "" }).map(function(r) {
          var p = r.split("\t")
          return { time: Number(p[0]), dir: p[1], file: p[2] }
        })
        rows.sort(function(a, b) { return b.time - a.time })
        var out = []
        // Open tabs first, in tab order; then other notes in the folder; then closed ones, newest first.
        var searchText = function(name, file, text) {
          var body = /\.svg$/i.test(file) ? Ink.parseSvg(text).filter(function(t) { return typeof t.txt === "string" }).map(function(t) { return t.txt }).join("\n") : String(text)
          return (name + "\n" + body.slice(0, 20000)).toLowerCase()
        }
        for (var i = 0; i < root.tabs.length; i++)
          out.push({ name: root.title(i), path: "", trashed: false, tabIndex: i, search: searchText(root.title(i), root.tabs[i].file, root.tabs[i].text) })
        for (var pass = 0; pass < 2; pass++) {
          for (var k = 0; k < rows.length; k++) {
            var trashed = rows[k].dir === root.trashDir
            if (trashed !== (pass === 1)) continue
            if (!trashed && root.tabs.some(function(t) { return t.file === rows[k].file })) continue
            var path = rows[k].dir + "/" + rows[k].file
            // Show the note's first line; older notes were saved under generated names.
            // (not named `text`: a var is hoisted and would hide the collector's text above)
            var svg = /\.svg$/i.test(path), body = root.readFile(path)
            var name = svg ? rows[k].file.replace(/( ~\d{8}-\d{6})?\.svg$/i, "") : root.baseName(Names.markdownFirstLine(body))
            out.push({ name: name, path: path, trashed: trashed, tabIndex: -1, search: searchText(name, path, body) })
          }
        }
        root.noteEntries = out
      }
    }
  }

  function openEntry(entry) {
    modal = ""
    if (entry.tabIndex >= 0) { selectTab(entry.tabIndex); root.focusMain(); return }
    if (!entry.path) return
    var text = readFile(entry.path)
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    var tab
    if (entry.trashed) {
      // Restore: write it back into the folder, then drop the closed copy.
      tab = makeTab(text, /\.svg$/i.test(entry.path))
      tab.dirty = false
      tab.onDisk = true
      tab.diskText = text
      writeFile(pathOf(tab.file), text, function() { removeFile(entry.path) })
    } else {
      tab = { file: entry.path.slice(entry.path.lastIndexOf("/") + 1), text: text, diskText: text, cursor: 0, dirty: false, onDisk: true, md: true }
    }
    tabs = tabs.concat([tab])
    current = tabs.length - 1
    showCurrent()
    scheduleSave()
    root.focusMain()
  }

  // ---- Formatting (right-click bar, Ctrl+B / Ctrl+I) ------------------------
  function markEdited() {
    if (settings.wordCount) countTimer.restart()
    if (loadingText) return
    editorDirty = true
    if (confirmCloseIndex === current) confirmCloseIndex = -1
    revision++
    scheduleSave()
  }

  // Applies to the selection, or to the word under the cursor when nothing is selected.
  function toggleFont(prop) {
    if (editor.selectionStart === editor.selectionEnd) editor.selectWord()
    if (editor.selectionStart === editor.selectionEnd) return
    var f = editor.cursorSelection.font
    f[prop] = !f[prop]
    editor.cursorSelection.font = f
    markEdited()
  }

  function clearFormatting() {
    if (editor.selectionStart === editor.selectionEnd) return
    var f = editor.cursorSelection.font
    f.bold = false; f.italic = false; f.strikeout = false; f.underline = false
    editor.cursorSelection.font = f
    markEdited()
  }

  function setFontSize(size) { setSetting("fontSize", Math.max(10, Math.min(40, size))) }

  // ---- Insert image ----------------------------------------------------------
  // The picked image is copied into images/ beside the notes (large ones scaled
  // down to fit), so the note keeps working if the original moves.
  property int insertPos: 0
  property string pendingImage: ""
  property bool pasteToCanvas: false  // the image being saved goes on the canvas, not into the note
  property var pasteTab: null         // the tab it was meant for; nothing is placed if another tab is open by then

  function pickImage() {
    if (copyImage.running) return
    pasteTab = tabs[current]
    pasteToCanvas = drawing
    insertPos = editor.cursorPosition
    pickerOpen = true
    imagePicker.open()
  }

  FileDialog {
    id: imagePicker
    title: strings.t("fmt.image")
    fileMode: FileDialog.OpenFile
    nameFilters: [strings.t("imageFiles") + " (*.png *.jpg *.jpeg *.gif *.webp *.bmp)"]
    currentFolder: "file://" + root.home + "/Pictures"
    onRejected: root.pickerOpen = false
    onAccepted: {
      root.pickerOpen = false
      if (copyImage.running) return
      var src = decodeURIComponent(String(selectedFile).replace(/^file:\/\//, ""))
      root.pendingImage = "images/" + Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss-zzz") + ".png"
      copyImage.command = ["sh", "-c", 'e=$(printf %s "${1##*.}" | tr A-Z a-z)\n'
        + 'case "$e" in png|jpg|jpeg|gif|webp|bmp) ;; *) exit 1 ;; esac\n'
        + 'mkdir -p "$(dirname "$2")" && magick "$e:$1[0]" -resize "1920x>" "png:$2"',
                           "sh", src, (root.pasteToCanvas ? root.drawDir : root.textDir) + "/" + root.pendingImage]
      copyImage.running = true
    }
  }

  // Ctrl+V: an image on the clipboard (a screenshot, say) is saved into
  // images/ like a picked one; anything else pastes as usual. Exit 3 = no image.
  function pasteClipboard() {
    if (copyImage.running) return
    pasteTab = tabs[current]
    pasteToCanvas = drawing
    insertPos = editor.cursorPosition
    pendingImage = "images/" + Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss-zzz") + ".png"
    copyImage.command = ["sh", "-c", 't=$(wl-paste --list-types 2>/dev/null | grep -m1 -xE "image/(png|jpeg|gif|webp|bmp)") || exit 3\n'
      + 'mkdir -p "$(dirname "$1")" && wl-paste --no-newline --type "$t" | magick "${t#image/}:-[0]" -resize "1920x>" "png:$1"',
      "sh", (pasteToCanvas ? drawDir : textDir) + "/" + pendingImage]
    copyImage.running = true
  }

  Process {
    id: copyImage
    onExited: function(code) {
      // Placed only if the tab it was meant for is still open; the file stays in images/ either way.
      if (root.tabs[root.current] !== root.pasteTab) return
      if (code === 3) { if (!root.pasteToCanvas) { editor.paste(); root.markEdited() } return }
      if (code !== 0) { root.showNotice(strings.t("imageError")); return }
      if (root.pasteToCanvas) { root.addCanvasImage(root.pendingImage); return }
      // Paragraph separators put the image on a line of its own.
      var src = encodeURI(root.pendingImage)
      editor.insert(Math.min(root.insertPos, editor.length),
                    " " + root.imageTag(src, Math.min(600, root.naturalWidth(src))) + " ")
      root.markEdited()
      root.focusMain()
    }
  }

  // Shortcuts for both the editor and the drawing pad.
  function handleKey(event) {
    if (root.keyCapture) { root.captureKey(event); event.accepted = true; return }
    var ctrl = event.modifiers & Qt.ControlModifier
    var shift = event.modifiers & Qt.ShiftModifier
    if (root.modal === "welcome" && (event.key === Qt.Key_Right || event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
      root.tourNext(); event.accepted = true; return
    }
    if (root.modal === "welcome" && event.key === Qt.Key_Left) { root.tourStep = Math.max(0, root.tourStep - 1); event.accepted = true; return }
    if (event.key === Qt.Key_Escape) {
      if (root.modal !== "") root.modal = ""
      else if (root.settingsOpen || root.plusMenuOpen || root.paletteOpen) { root.settingsOpen = false; root.plusMenuOpen = false; root.paletteOpen = false }
      else if (root.confirmCloseIndex >= 0) root.confirmCloseIndex = -1
      else if (root.findOpen) root.closeFind()
      else root.dismiss()
    } else if (ctrl && shift && event.key === Qt.Key_T) root.reopenTab()
    else if (ctrl && event.key === Qt.Key_D) root.toggleKind()
    else if (ctrl && event.key === Qt.Key_F && !root.drawing) root.openFind(false)
    else if (ctrl && event.key === Qt.Key_F && root.drawing) root.fitAll()
    else if (ctrl && shift && event.key === Qt.Key_C && root.drawing) root.copyCanvasImage()
    else if (ctrl && shift && event.key === Qt.Key_Left) root.moveTab(-1)
    else if (ctrl && shift && event.key === Qt.Key_Right) root.moveTab(1)
    else if (ctrl && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !root.drawing) root.toggleChecklist()
    else if (ctrl && event.key === Qt.Key_R && !root.drawing) root.remindLine()
    else if (ctrl && shift && event.key === Qt.Key_O && !root.drawing) root.readImageText()
    else if (ctrl && event.key === Qt.Key_H && !root.drawing) root.openFind(true)
    else if (ctrl && !shift && event.key === Qt.Key_V) root.pasteClipboard()
    else if (root.drawing && root.selectedImage >= 0 && (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace)) root.deleteSelectedImage()
    else if (root.drawing && ctrl && (event.key === Qt.Key_Y || (shift && event.key === Qt.Key_Z))) root.redoDraw()
    else if (root.drawing && ctrl && event.key === Qt.Key_Z) root.undoDraw()
    else if (ctrl && event.key === Qt.Key_T) root.newTab()
    else if (ctrl && event.key === Qt.Key_W) root.closeTab(root.current)
    else if (ctrl && event.key === Qt.Key_S) root.save()
    else if (ctrl && event.key === Qt.Key_B) root.toggleFont("bold")
    else if (ctrl && event.key === Qt.Key_I) root.toggleFont("italic")
    else if (ctrl && event.key === Qt.Key_O) root.showNotes()
    else if (event.key === Qt.Key_F1) { root.settingsOpen = false; root.modal = root.modal === "guide" ? "" : "guide" }
    else if (ctrl && event.key === Qt.Key_Comma) { root.modal = ""; root.settingsOpen = !root.settingsOpen }
    else if (ctrl && (event.key === Qt.Key_Equal || event.key === Qt.Key_Plus)) { if (root.drawing) root.zoomStep(1); else root.sizeStep(1) }
    else if (ctrl && event.key === Qt.Key_Minus) { if (root.drawing) root.zoomStep(-1); else root.sizeStep(-1) }
    else if (ctrl && event.key === Qt.Key_0) { if (root.drawing) root.resetView(); else root.sizeStep(0) }
    else if (ctrl && (event.key === Qt.Key_Tab || event.key === Qt.Key_PageDown))
      root.selectTab((root.current + 1) % root.tabs.length)
    else if (ctrl && (event.key === Qt.Key_Backtab || event.key === Qt.Key_PageUp))
      root.selectTab((root.current - 1 + root.tabs.length) % root.tabs.length)
    else if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_9)
      root.selectTab(Math.min(event.key - Qt.Key_1, root.tabs.length - 1))
    else return
    event.accepted = true
  }

  // ---- Shortcut (Preferences) ---------------------------------------------------
  // The key that toggles the notes lives in Hyprland's bindings.lua. Change
  // captures the next key combination pressed here; shortcut.sh checks it isn't
  // taken and rewrites only the Omanotes line (backed up first; restored if
  // Hyprland reports a new config error).
  readonly property string bindingsPath: home + "/.config/hypr/bindings.lua"
  property string shortcut: ""       // as written in bindings.lua, e.g. "SUPER + Z"; "" when not found
  property bool keyCapture: false
  property string keyStatus: ""
  readonly property string shortcutLabel: shortcut.split(" + ").map(function(t) { return t.length > 1 && t.charAt(0) !== "F" ? t.charAt(0) + t.slice(1).toLowerCase() : t }).join("+")

  function readShortcut() {
    var lines = readFile(bindingsPath).split("\n")
    for (var i = 0; i < lines.length; i++) {
      if (/^\s*--/.test(lines[i]) || lines[i].indexOf("toggle " + pluginId) < 0) continue
      var m = lines[i].match(/o\.bind\("([^"]*)"/)
      if (m) { shortcut = m[1]; return }
    }
    shortcut = ""
  }

  // Hyprland's name for a key, or "" for one this doesn't offer.
  function keyName(k) {
    if (k >= Qt.Key_A && k <= Qt.Key_Z) return String.fromCharCode(k)
    if (k >= Qt.Key_0 && k <= Qt.Key_9) return String.fromCharCode(k)
    if (k >= Qt.Key_F1 && k <= Qt.Key_F12) return "F" + (k - Qt.Key_F1 + 1)
    var named = {}
    named[Qt.Key_Space] = "SPACE"; named[Qt.Key_Return] = "RETURN"; named[Qt.Key_Enter] = "RETURN"; named[Qt.Key_Tab] = "TAB"
    named[Qt.Key_Comma] = "COMMA"; named[Qt.Key_Period] = "PERIOD"; named[Qt.Key_Slash] = "SLASH"; named[Qt.Key_Minus] = "MINUS"
    named[Qt.Key_Equal] = "EQUAL"; named[Qt.Key_Semicolon] = "SEMICOLON"; named[Qt.Key_Apostrophe] = "APOSTROPHE"
    named[Qt.Key_BracketLeft] = "BRACKETLEFT"; named[Qt.Key_BracketRight] = "BRACKETRIGHT"; named[Qt.Key_Backslash] = "BACKSLASH"
    named[Qt.Key_QuoteLeft] = "GRAVE"
    return named[k] || ""
  }

  function captureKey(event) {
    var k = event.key
    if ([Qt.Key_Shift, Qt.Key_Control, Qt.Key_Alt, Qt.Key_AltGr, Qt.Key_Meta, Qt.Key_Super_L, Qt.Key_Super_R].indexOf(k) >= 0) return
    if (k === Qt.Key_Escape) { keyCapture = false; keyStatus = ""; return }
    var name = keyName(k)
    if (!name) { keyStatus = strings.t("key.unsupported"); return }
    var mods = [], mask = 0, m = event.modifiers
    if (m & Qt.MetaModifier) { mods.push("SUPER"); mask |= 64 }
    if (m & Qt.ControlModifier) { mods.push("CTRL"); mask |= 4 }
    if (m & Qt.AltModifier) { mods.push("ALT"); mask |= 8 }
    if (m & Qt.ShiftModifier) { mods.push("SHIFT"); mask |= 1 }
    if (!(mask & (64 | 4 | 8))) { keyStatus = strings.t("key.needMod"); return }
    keyCapture = false
    setShortcut(mods.concat([name]).join(" + "), mask, name)
  }

  property string pendingShortcut: ""
  function setShortcut(combo, mask, key) {
    if (combo === shortcut) { keyStatus = ""; return }
    pendingShortcut = combo
    keyStatus = strings.t("key.saving")
    // shortcut.sh sits beside this file (no shell code inside a JavaScript string).
    shortcutProc.command = ["sh", String(Qt.resolvedUrl("shortcut.sh")).replace(/^[a-z]+:\/\//, ""), bindingsPath, pluginId, combo, String(mask), key]
    shortcutProc.running = true
  }

  Process {
    id: shortcutProc
    stdout: StdioCollector { id: shortcutOut }
    onExited: function(code) {
      var out = shortcutOut.text.trim()
      var label = root.pendingShortcut.split(" + ").map(function(t) { return t.length > 1 && t.charAt(0) !== "F" ? t.charAt(0) + t.slice(1).toLowerCase() : t }).join("+")
      if (code === 0) { root.readShortcut(); root.keyStatus = strings.t("key.saved").arg(label) }
      else if (code === 3) root.keyStatus = strings.t("key.taken").arg(label).arg(out)
      else if (code === 4) root.keyStatus = strings.t("key.noFile")
      else root.keyStatus = strings.t("key.failed").arg(out)
    }
  }

  // ---- Guide (F1) ---------------------------------------------------------
  readonly property var guideRows: [
    [root.shortcutLabel || "Super+Z", "guide.toggle"], ["Esc", "guide.hide"],
    ["Ctrl+T", "guide.new"], ["Ctrl+W", "guide.close"], ["Ctrl+Shift+T", "guide.reopen"], ["Ctrl+F / Ctrl+H", "guide.find"], ["Ctrl+Enter", "guide.check"], ["Ctrl+R", "guide.remind"], ["Ctrl+Shift+O", "guide.ocr"], ["[[Name]]", "guide.link"], ["Ctrl+Shift+←/→", "guide.moveTab"], ["guide.canvasKeys", "guide.canvas"], ["Ctrl+D", "guide.draw"], ["guide.panKey", "guide.pan"],
    ["Ctrl+Tab", "guide.next"], ["Ctrl+1–9", "guide.jump"], ["Ctrl+O", "guide.notes"],
    ["Ctrl+= / − / 0", "guide.zoom"], ["Ctrl+S", "guide.save"], ["Ctrl+,", "guide.settings"], ["F1", "guide.guide"],
    ["Ctrl+Z / Ctrl+Shift+Z", "guide.undo"], ["Ctrl+B / Ctrl+I", "guide.boldItalic"], ["guide.ctrlClickKey", "guide.ctrlClick"],
    ["guide.notchKey", "guide.notch"], ["guide.notchMiddleKey", "guide.right"], ["guide.rightKey", "guide.notchMiddle"],
    ["guide.notchDoubleKey", "guide.notchDouble"],
    ["guide.edgesKey", "guide.edges"], ["guide.dotKey", "guide.dot"]
  ]

  function setSetting(key, value) {
    var s = {}
    for (var k in settings) s[k] = settings[k]
    s[key] = value
    settings = s
    scheduleSave()
  }

  // ---- Geometry ------------------------------------------------------------
  // The window is an ordinary floating Hyprland window (float + pin via the
  // rule placementLua() sends before each opening), so Hyprland moves and resizes it.
  // These dispatches only restore what was saved and keep its rounding in step.
  readonly property string target: 'window = "title:^carl-notes$"'
  property bool mapped: false

  function hypr(step) { Quickshell.execDetached(["hyprctl", "dispatch", step]) }

  // A window rule swapped in before the window maps: Hyprland then opens it
  // at the saved spot (clamped to the focused monitor) with matching corners,
  // and the only animation left is the fade. Saved x/y are global; rule
  // positions are monitor-relative.
  function placementLua() {
    var place = settings.x >= 0 && settings.y >= 0
      ? 'local m = hl.get_active_monitor()\n'
        + 'local mw, mh = m.width / m.scale, m.height / m.scale\n'
        + 'local x = math.floor(math.max(0, math.min(' + settings.x + ' - m.x, mw - ' + winW + ')))\n'
        + 'local y = math.floor(math.max(0, math.min(' + settings.y + ' - m.y, mh - ' + winH + ')))\n'
        + 'rule.move = { tostring(x), tostring(y) }\n'
      : 'rule.center = true\n'
    // float/pin/look live here so the plugin works with no config edits; "popin 100%" never scales, so opening is a plain fade.
    return 'local rule = { match = { title = "^carl-notes$" }, float = true, pin = true, border_size = 0, no_shadow = true, animation = "popin 100%", rounding = ' + radius + ' }\n'
      + place
      + 'if _G.carl_notes_rule then _G.carl_notes_rule:set_enabled(false) end\n'
      + '_G.carl_notes_rule = hl.window_rule(rule)\n'
  }

  readonly property int winW: Math.max(settings.w, minW)
  readonly property int winH: Math.max(settings.h, minH)

  // shortcut: each opening leaves one disabled rule behind in Hyprland until its next config reload; fine at human toggle rates.
  Process {
    id: placeProc
    onExited: if (root.opened) {
      root.mapped = true
      Qt.callLater(function() { root.focusMain() })
    }
  }

  function resetGeometry() {
    var s = sanitizeSettings(settings)
    s.x = -1; s.y = -1; s.w = defaults.w; s.h = defaults.h
    settings = s
    scheduleSave()
    hypr('hl.dsp.window.resize({ x = ' + s.w + ', y = ' + s.h + ', ' + target + ' })')
    hypr('hl.dsp.window.center({ ' + target + ' })')
  }

  onRadiusChanged: if (mapped) hypr('hl.dsp.window.set_prop({ prop = "rounding", value = "' + radius + '", ' + target + ' })')

  Process {
    id: geometryProc
    command: ["hyprctl", "clients", "-j"]
    stdout: StdioCollector {
      onStreamFinished: {
        try {
          var clients = JSON.parse(text)
          for (var i = 0; i < clients.length; i++) {
            if (clients[i].title !== "carl-notes") continue
            var s = root.sanitizeSettings(root.settings)
            s.x = clients[i].at[0]; s.y = clients[i].at[1]
            s.w = clients[i].size[0]; s.h = clients[i].size[1]
            root.settings = s
            root.save()
            break
          }
        } catch (e) {}
      }
    }
    onExited: if (!root.opened) root.mapped = false
  }

  // ---- Window ------------------------------------------------------------
  FloatingWindow {
    id: window
    title: "carl-notes"
    visible: root.mapped && root.loaded
    implicitWidth: root.winW
    implicitHeight: root.winH
    minimumSize: Qt.size(root.minW, root.minH)
    color: "transparent"

    // Closed by Hyprland (e.g. the close-window key) rather than Super+Z:
    // save, and get back in step so the next Super+Z opens it again.
    onVisibleChanged: if (!visible && root.mapped) {
      root.mapped = false
      if (root.opened) { root.save(); root.opened = false; root.settingsOpen = false }
      window.visible = Qt.binding(function() { return root.mapped && root.loaded })
    }

    Rectangle {
      id: card
      anchors.fill: parent
      radius: root.radius
      color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, root.settings.opacity)
      clip: true

      // Dot grid lined up with the text: one row under each line, columns from
      // the text's left edge, spaced by the real line step and scrolled with it.
      TextEdit {
        id: lineProbe
        visible: false
        textFormat: TextEdit.RichText
        font: editor.font
        Component.onCompleted: text = root.markdownToHtml("x\n\nx") // same paragraph spacing as a note
        // contentHeight makes these re-measure once the text is laid out, and on font changes.
        readonly property rect first: { contentHeight; return positionToRectangle(0) }
        readonly property real step: { contentHeight; return Math.max(8, positionToRectangle(2).y - positionToRectangle(0).y) }
      }

      Canvas {
        id: dots
        anchors.fill: parent
        visible: root.settings.dots
        property color dotColor: root.tint(0.14)
        property real step: root.drawing ? lineProbe.step * root.viewScale : lineProbe.step
        property real originX: root.drawing ? pad.x + root.panX : flick.x
        property real originY: root.drawing ? pad.y + root.panY : flick.y + lineProbe.first.y + lineProbe.first.height + 2 - flick.contentY
        onDotColorChanged: requestPaint()
        onStepChanged: requestPaint()
        onOriginYChanged: requestPaint()
        onOriginXChanged: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
          var ctx = getContext("2d")
          ctx.reset()
          ctx.fillStyle = dotColor
          var step = dots.step
          while (step < 10) step *= 2 // zoomed out: every other dot, still on the grid
          var x0 = originX - Math.floor((originX - 6) / step) * step
          var y0 = originY - Math.floor((originY - 6) / step) * step
          for (var x = x0; x < width - 6; x += step)
            for (var y = y0; y < height - 6; y += step)
              ctx.fillRect(Math.round(x) - 0.75, Math.round(y) - 0.75, 1.5, 1.5)
        }
      }

      // ---- Drag notch, top centre: the compositor moves the window ----
      Item {
        id: notch
        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
        width: 120; height: 16
        HoverHandler { id: notchHover; cursorShape: notchDrag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor }
        DragHandler {
          id: notchDrag
          target: null
          dragThreshold: 0
          onActiveChanged: if (active) notch.Window.window.startSystemMove()
        }
        TapHandler { onDoubleTapped: root.resetGeometry() }
        TapHandler { acceptedButtons: Qt.RightButton; onTapped: { root.modal = ""; root.settingsOpen = !root.settingsOpen } }
        // The format bar stays until the notch is middle-clicked again.
        TapHandler { acceptedButtons: Qt.MiddleButton; onTapped: root.setSetting("toolbar", !root.settings.toolbar) }
        Rectangle {
          anchors.centerIn: parent
          width: 40; height: 4; radius: 2
          // Accent once everything is on disk (and on hover); plain while a save is pending.
          color: notchHover.hovered || notchDrag.active || root.isSaved ? Color.accent : root.tint(0.22)
          Behavior on color { ColorAnimation { duration: Style.duration(150) } }
        }
      }

      // ---- Top bar: settings, tabs, new tab ----
      Row {
        id: topBar
        anchors { top: parent.top; left: parent.left; right: parent.right; topMargin: 16; leftMargin: root.pad - 10; rightMargin: root.pad - 10 }
        height: 28
        spacing: 4


        ListView {
          id: tabList
          orientation: ListView.Horizontal
          // Sized from measured titles, not contentWidth, which depends on the width and loops.
          readonly property real tabsWidth: {
            root.revision; root.confirmCloseIndex
            var w = spacing * Math.max(0, root.tabs.length - 1)
            for (var i = 0; i < root.tabs.length; i++)
              w += Math.ceil(labelMetrics.advanceWidth(i === root.confirmCloseIndex ? strings.t("closeTab") : root.title(i))) + Math.ceil(closeMetrics.advanceWidth("×")) + 22
            return w
          }
          FontMetrics { id: labelMetrics; font.family: root.fontFamily; font.pixelSize: 12 }
          FontMetrics { id: closeMetrics; font.pixelSize: 14 }
          width: Math.min(tabsWidth, topBar.width - 28 - topBar.spacing)
          height: topBar.height
          spacing: 2
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          model: root.tabs.length
          currentIndex: root.current
          highlightFollowsCurrentItem: false
          onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

          delegate: Rectangle {
            id: tab
            required property int index
            readonly property bool isCurrent: index === root.current
            readonly property bool confirming: index === root.confirmCloseIndex
            width: tabLabel.implicitWidth + closeGlyph.width + 22
            height: topBar.height
            radius: Math.min(6, root.radius)
            color: isCurrent ? root.tint(0.08) : (tabMouse.containsMouse ? root.tint(0.04) : "transparent")

            Text {
              id: tabLabel
              anchors { left: parent.left; leftMargin: 10; verticalCenter: parent.verticalCenter }
              textFormat: Text.PlainText
              text: tab.confirming ? strings.t("closeTab") : root.title(tab.index)
              color: tab.confirming || (root.revision, !!root.tabs[tab.index] && !!root.tabs[tab.index].conflict) ? Color.urgent
                     : (tab.isCurrent ? root.fgColor : root.mutedColor)
              font.family: root.fontFamily
              font.pixelSize: 12
            }
            Text {
              id: closeGlyph
              anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
              textFormat: Text.PlainText
              text: "×"
              color: tab.confirming ? Color.urgent : root.mutedColor
              opacity: tabMouse.containsMouse || tab.confirming ? 1 : 0
              font.pixelSize: 14
            }
            MouseArea {
              id: tabMouse
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.LeftButton | Qt.MiddleButton
              onClicked: function(mouse) {
                if (mouse.button === Qt.MiddleButton || mouse.x > closeGlyph.x - 4) root.closeTab(tab.index)
                else root.selectTab(tab.index)
                root.focusMain()
              }
            }
          }
        }

        IconButton {
          id: plusButton
          glyph: "+"
          label: strings.t("a11y.newTab")
          onRightClicked: { root.settingsOpen = false; root.plusMenuOpen = !root.plusMenuOpen }
          onClicked: { root.newTab(); root.focusMain() }
        }
      }

      // ---- Changed in another app: keep which version? ----
      Rectangle {
        id: conflictBar
        visible: { root.revision; return !!(root.tabs[root.current] && root.tabs[root.current].conflict) }
        anchors { top: topBar.bottom; left: parent.left; right: parent.right; topMargin: 8; leftMargin: root.pad - 10; rightMargin: root.pad - 10 }
        height: 34
        radius: Math.min(8, root.radius)
        color: Qt.rgba(Color.urgent.r, Color.urgent.g, Color.urgent.b, 0.14)
        Text {
          anchors { left: parent.left; leftMargin: 10; right: conflictButtons.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: strings.t("conflict.text")
          color: root.fgColor
          font.family: root.fontFamily
          font.pixelSize: 12
        }
        Row {
          id: conflictButtons
          anchors { right: parent.right; rightMargin: 4; verticalCenter: parent.verticalCenter }
          spacing: 4
          TextButton { label: strings.t("conflict.theirs"); onClicked: { root.resolveConflict(false); root.focusMain() } }
          TextButton { label: strings.t("conflict.mine"); primary: true; onClicked: { root.resolveConflict(true); root.focusMain() } }
        }
      }

      // ---- Find bar (Ctrl+F), replace row (Ctrl+H) ----
      Rectangle {
        id: findBar
        visible: root.findOpen && !root.drawing
        z: 6
        anchors { top: conflictBar.visible ? conflictBar.bottom : topBar.bottom; right: parent.right; topMargin: 8; rightMargin: root.pad - 10 }
        width: Math.min(340, parent.width - 2 * root.pad + 20)
        height: findColumn.implicitHeight + 12
        radius: Math.min(8, root.radius)
        color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.96)
        border.width: 1
        border.color: root.tint(0.12)
        MouseArea { anchors.fill: parent }   // clicks here don't reach the note below

        Column {
          id: findColumn
          anchors { left: parent.left; right: parent.right; top: parent.top; margins: 6 }
          spacing: 4

          Item {
            width: parent.width
            height: 28
            FindField {
              id: findInput
              anchors { left: parent.left; right: findCount.left; rightMargin: 6; verticalCenter: parent.verticalCenter }
              placeholder: strings.t("find.find")
              text: root.findQuery
              onTextEdited: { root.findQuery = text; root.runFind(0) }
              Keys.onPressed: function(event) {
                var ctrl = event.modifiers & Qt.ControlModifier
                if (event.key === Qt.Key_Escape) root.closeFind()
                else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.runFind(event.modifiers & Qt.ShiftModifier ? -1 : 1)
                else if (ctrl && event.key === Qt.Key_H) { root.replaceOpen = !root.replaceOpen; if (root.replaceOpen) Qt.callLater(function() { replaceInput.focusInput() }) }
                else if (ctrl && event.key === Qt.Key_F) selectAll()
                else if (event.key === Qt.Key_Tab && root.replaceOpen) replaceInput.focusInput()
                else return
                event.accepted = true
              }
            }
            Text {
              id: findCount
              anchors { right: findButtons.left; rightMargin: 4; verticalCenter: parent.verticalCenter }
              textFormat: Text.PlainText
              text: root.findHits.length ? strings.t("find.count").arg(root.findIndex + 1).arg(root.findHits.length)
                  : (root.findQuery ? strings.t("find.none") : "")
              color: root.findQuery && !root.findHits.length ? Color.urgent : root.mutedColor
              font.family: root.fontFamily
              font.pixelSize: 11
            }
            Row {
              id: findButtons
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              IconButton { label: strings.t("a11y.previous"); glyph: "‹"; onClicked: root.runFind(-1) }
              IconButton { label: strings.t("a11y.next"); glyph: "›"; onClicked: root.runFind(1) }
              IconButton { label: strings.t("a11y.closeFind"); glyph: "×"; onClicked: root.closeFind() }
            }
          }

          Item {
            visible: root.replaceOpen
            width: parent.width
            height: visible ? 28 : 0
            FindField {
              id: replaceInput
              anchors { left: parent.left; right: replaceButtons.left; rightMargin: 6; verticalCenter: parent.verticalCenter }
              placeholder: strings.t("find.replaceWith")
              text: root.replaceWith
              onTextEdited: root.replaceWith = text
              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Escape) root.closeFind()
                else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.replaceOne()
                else if (event.key === Qt.Key_Backtab || event.key === Qt.Key_Tab) findInput.focusInput()
                else return
                event.accepted = true
              }
            }
            Row {
              id: replaceButtons
              anchors { right: parent.right; verticalCenter: parent.verticalCenter }
              spacing: 4
              TextButton { label: strings.t("find.replace"); onClicked: root.replaceOne() }
              TextButton { label: strings.t("find.all"); onClicked: root.replaceAll() }
            }
          }
        }
      }

      // ---- Editor ----
      Flickable {
        id: flick
        visible: !root.drawing
        anchors { top: conflictBar.visible ? conflictBar.bottom : topBar.bottom; left: parent.left; right: parent.right; bottom: formatBar.visible ? formatBar.top : parent.bottom
                  // Preference: a readable column (at most 720px wide) in a wide window.
                  leftMargin: Math.max(root.pad, root.settings.narrow ? (parent.width - 720) / 2 : 0)
                  rightMargin: Math.max(root.pad, root.settings.narrow ? (parent.width - 720) / 2 : 0)
                  topMargin: 14; bottomMargin: formatBar.visible ? 10 : root.pad }
        contentWidth: width
        contentHeight: editor.contentHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        function ensureVisible(r) {
          if (contentY >= r.y) contentY = r.y
          else if (contentY + height <= r.y + r.height) contentY = r.y + r.height - height
        }

        // Clicking empty space below the text still focuses the editor.
        MouseArea {
          width: flick.width
          height: Math.max(flick.height, editor.contentHeight)
          acceptedButtons: Qt.LeftButton | Qt.RightButton
          onPressed: function(m) {
            if (m.button === Qt.RightButton) { root.setSetting("toolbar", true); return }
            root.focusMain(); editor.cursorPosition = editor.length; m.accepted = false
          }
        }

        TextEdit {
          id: editor
          width: flick.width
          wrapMode: TextEdit.Wrap
          textFormat: TextEdit.RichText
          baseUrl: "file://" + root.textDir + "/"
          color: root.fgColor
          selectionColor: Color.accent
          selectedTextColor: root.bgColor
          font.family: root.fontFamily
          font.pixelSize: root.settings.fontSize
          selectByMouse: true
          persistentSelection: true
          focus: true
          cursorDelegate: Rectangle { width: 2; color: Color.accent }
          onCursorRectangleChanged: flick.ensureVisible(cursorRectangle)
          // Reading `text` here would rebuild the Markdown on every keystroke; it's
          // done once per save instead (syncCurrent).
          onTextChanged: root.markEdited()

          // Right-click shows the format bar; Ctrl+click opens a link.
          TapHandler {
            acceptedButtons: Qt.RightButton
            onTapped: root.setSetting("toolbar", true)
          }
          TapHandler {
            acceptedModifiers: Qt.ControlModifier
            onTapped: function(point) {
              var link = editor.linkAt(point.position.x, point.position.y)
              if (/^note:/.test(link)) { try { root.openNoteByName(decodeURIComponent(link.slice(5))) } catch (e) {} return }
              if (link && Names.isOpenableLink(link)) { Qt.openUrlExternally(link); return }
              // [[Name]] typed but not yet shown as a link
              var pos = editor.positionAt(point.position.x, point.position.y), plain = editor.getText(0, editor.length)
              var open = plain.lastIndexOf("[[", pos), close = plain.indexOf("]]", Math.max(open, 0))
              if (open >= 0 && close >= pos - 2 && plain.slice(open, close).indexOf("\n") < 0 && plain.slice(open + 2, close).indexOf("\u2029") < 0)
                root.openNoteByName(plain.slice(open + 2, close))
            }
          }
          TapHandler {
            acceptedModifiers: Qt.NoModifier
            onTapped: function(point) {
              var pos = editor.positionAt(point.position.x, point.position.y)
              var b = root.blockRange(pos)
              if (point.position.x < editor.positionToRectangle(b.start).x - 2
                  && /class="(un)?checked"/.test(editor.getFormattedText(b.start, b.end))) root.toggleChecklist(b.start)
            }
          }
          HoverHandler { cursorShape: editor.hoveredLink ? Qt.PointingHandCursor : Qt.IBeamCursor }

          Keys.onPressed: function(event) { root.handleKey(event) }
        }
      }

      // ---- Drawing pad: fills the tab below the tabs ----
      Item {
        id: pad
        visible: root.drawing
        // Runs under the format bar, which floats on top, so strokes aren't cut off above it.
        anchors { top: conflictBar.visible ? conflictBar.bottom : topBar.bottom; left: parent.left; right: parent.right; bottom: parent.bottom; topMargin: 6 }
        clip: true
        Keys.onPressed: function(event) { root.handleKey(event) }

        // While the view moves, the last drawing is shifted and scaled to match
        // (cheap), and the strokes are redrawn at most every 100ms (costly on big canvases).
        Canvas {
          id: inkCanvas
          width: pad.width
          height: pad.height
          property real paintedS: 1
          property real paintedX: 0
          property real paintedY: 0
          readonly property real k: root.viewScale / paintedS
          x: root.panX - k * paintedX
          y: root.panY - k * paintedY
          transform: Scale { xScale: inkCanvas.k; yScale: inkCanvas.k }
          Timer { id: viewPaint; interval: 100; onTriggered: inkCanvas.requestPaint() }
          property color ink: root.fgColor  // repaint when the theme or mode changes
          property color accent: Color.accent
          property var list: root.strokes
          property var view: [root.viewScale, root.panX, root.panY]
          onViewChanged: { if (!viewPaint.running) viewPaint.start(); live.requestPaint() }
          property int selection: root.selectedImage
          onSelectionChanged: requestPaint()
          onInkChanged: requestPaint()
          onAccentChanged: requestPaint()
          onListChanged: requestPaint()
          onVisibleChanged: requestPaint()
          onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            ctx.lineCap = "round"; ctx.lineJoin = "round"
            paintedS = root.viewScale; paintedX = root.panX; paintedY = root.panY
            ctx.translate(paintedX, paintedY); ctx.scale(paintedS, paintedS)
            for (var i = 0; i < list.length; i++) {
              ctx.globalAlpha = list[i].hl ? Ink.highlightOpacity : 1
              root.paintStroke(ctx, list[i])
            }
            ctx.globalAlpha = 1
            var sel = list[root.selectedImage]
            if (sel && (sel.img || typeof sel.txt === "string")) {
              var px = 1 / paintedS, box = Ink.itemBox(sel)
              ctx.strokeStyle = Color.accent
              ctx.lineWidth = 1.5 * px
              ctx.strokeRect(box.x, box.y, box.w, box.h)
              ctx.fillStyle = Color.accent
              ctx.fillRect(box.x + box.w - 5 * px, box.y + box.h - 5 * px, 10 * px, 10 * px) // resize handle
            }
          }
          onImageLoaded: requestPaint()
          // The finished stroke is now on this canvas; drop the live copy.
          onPainted: if (root.liveStroke && !padMouse.pressed) { root.liveStroke = null; live.requestPaint() }
        }
        Canvas {
          id: live
          anchors.fill: parent
          onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            ctx.lineCap = "round"; ctx.lineJoin = "round"
            ctx.translate(root.panX, root.panY); ctx.scale(root.viewScale, root.viewScale)
            if (root.liveStroke) {
              ctx.globalAlpha = root.liveStroke.hl ? Ink.highlightOpacity : 1
              root.paintStroke(ctx, root.liveStroke)
            }
          }
        }
        MouseArea {
          id: padMouse
          anchors.fill: parent
          acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
          cursorShape: root.panning ? Qt.ClosedHandCursor : root.drawTool === "hand" ? Qt.OpenHandCursor : root.drawTool === "text" ? Qt.IBeamCursor : Qt.CrossCursor
          // Pen pressure while a stylus touches; undefined for a mouse.
          readonly property var pressure: stylus.active ? stylus.point.pressure : undefined
          onPressed: function(m) { root.padPress(m.x, m.y, m.button, pressure) }
          onPositionChanged: function(m) { root.padMove(m.x, m.y, pressedButtons & Qt.LeftButton, pressure) }
          onReleased: function(m) { root.padRelease(m.button) }
          onWheel: function(w) {
            if (w.modifiers & Qt.ControlModifier) root.zoomAt(w.x, w.y, Math.pow(1.0015, w.angleDelta.y))
            else if (w.pixelDelta.x || w.pixelDelta.y) root.panBy(w.pixelDelta.x, w.pixelDelta.y)
            else root.panBy(w.angleDelta.x / 2, w.angleDelta.y / 2)
          }
        }
        TextInput {
          id: textInput
          visible: !!root.textDraft
          x: root.textDraft ? root.panX + root.textDraft.x * root.viewScale : 0
          y: root.textDraft ? root.panY + root.textDraft.y * root.viewScale : 0
          width: Math.max(80, contentWidth + 20)
          color: root.strokeColor({ c: root.drawColor })
          selectionColor: Color.accent
          font.family: "monospace"
          font.pixelSize: Math.max(6, 20 * root.viewScale)
          maximumLength: 1000
          cursorDelegate: Rectangle { width: 2; color: Color.accent }
          onAccepted: { root.commitText(); root.focusMain() }
          onActiveFocusChanged: if (!activeFocus && root.textDraft) root.commitText()
          Keys.onEscapePressed: root.cancelText()
        }

        // Only reads a pen's pressure (a passive grab), so its input still reaches padMouse.
        PointHandler { id: stylus; acceptedDevices: PointerDevice.Stylus; target: null }
        PinchHandler {
          target: null
          property real last: 1
          onActiveChanged: last = 1
          onActiveScaleChanged: { root.zoomAt(centroid.position.x, centroid.position.y, activeScale / last); last = activeScale }
        }
      }

      // Preferences › Word count: a quiet count at the bottom left of a note.
      Text {
        visible: root.settings.wordCount && !root.drawing && root.countText !== ""
        anchors { left: parent.left; bottom: parent.bottom; leftMargin: root.pad; bottomMargin: 8 }
        textFormat: Text.PlainText
        text: root.countText
        color: root.mutedColor
        font.family: root.fontFamily
        font.pixelSize: 10
      }

      // Only shown when something is wrong.
      Text {
        visible: text !== ""
        anchors { left: parent.left; right: parent.right; bottom: formatBar.visible ? formatBar.top : parent.bottom; leftMargin: root.pad; rightMargin: root.pad; bottomMargin: 6 }
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: root.saveError || root.notice
        color: Color.urgent
        font.family: root.fontFamily
        font.pixelSize: 11
      }

      // ---- Format bar: a centred pill at the bottom; middle-click the notch to show or hide ----
      Rectangle {
        id: formatBar
        visible: root.settings.toolbar
        // Stays one centred line: the clipboard buttons (Ctrl+X/C/V still work)
        // go first, then buttons shrink. Widths come from fixed sizes, not the
        // laid-out row, so nothing depends on itself.
        readonly property real avail: card.width - 2 * root.pad - 12
        readonly property bool showClipboard: !root.drawing && avail >= 438   // 12 buttons, 4 dividers, size label
        readonly property bool compact: root.drawing ? avail < 590 : !showClipboard && avail < 339   // drawing: 16 buttons, zoom label, 5 dividers
        readonly property bool narrow: root.drawing && avail < 500    // canvas: zoom -/+, copy and redo go (keys still work)
        readonly property bool tiny: root.drawing && avail < 380      // canvas: clear and the zoom label go too
        anchors { bottom: parent.bottom; bottomMargin: 12; horizontalCenter: parent.horizontalCenter }
        width: formatRow.width + 12
        height: formatRow.height + 8
        radius: Math.min(10, root.radius)
        color: root.tint(0.05)
        border.width: 1
        border.color: root.tint(0.07)

        Row {
          id: formatRow
          anchors.centerIn: parent
          spacing: 2

            FmtButton { label: strings.t("a11y.undo"); glyph: "󰕌"; enabled: root.drawing ? root.undoStack.length > 0 : editor.canUndo; onClicked: if (root.drawing) root.undoDraw(); else { editor.undo(); root.markEdited() } }
            FmtButton { label: strings.t("a11y.redo"); visible: !formatBar.narrow; glyph: "󰑎"; enabled: root.drawing ? root.redoStack.length > 0 : editor.canRedo; onClicked: if (root.drawing) root.redoDraw(); else { editor.redo(); root.markEdited() } }
            FmtSeparator {}
            // Drawing tabs: pen, eraser, colour (ink or accent), pen size, clear.
            FmtButton { label: strings.t("a11y.pen"); visible: root.drawing; glyph: "󰏫"; active: root.drawTool === "pen"; onClicked: root.drawTool = "pen" }
            FmtButton { visible: root.drawing; glyph: "󰙒"; label: strings.t("a11y.marker"); active: root.drawTool === "marker"; onClicked: root.drawTool = "marker" }
            FmtButton { visible: root.drawing; glyph: "󰊄"; label: strings.t("a11y.text"); active: root.drawTool === "text"; onClicked: root.drawTool = "text" }
            FmtButton { label: strings.t("a11y.eraser"); visible: root.drawing; glyph: "󰇾"; active: root.drawTool === "eraser"; onClicked: root.drawTool = "eraser" }
            FmtButton { label: strings.t("a11y.hand"); visible: root.drawing; glyph: "󰆾"; active: root.drawTool === "hand"; onClicked: root.drawTool = "hand" }
            FmtSeparator { visible: root.drawing }
            FmtButton {
              visible: root.drawing
              active: root.paletteOpen
              onClicked: root.paletteOpen = !root.paletteOpen
              Rectangle { anchors.centerIn: parent; width: 14; height: 14; radius: 7; color: root.strokeColor({ c: root.drawColor }); border.width: 1; border.color: root.tint(0.25) }
              label: strings.t("a11y.colour")
            }
            FmtButton {
              visible: root.drawing
              label: strings.t("a11y.size")
              onClicked: { root.drawWidth = root.drawWidth === 3 ? 6 : root.drawWidth === 6 ? 12 : 3; root.drawTool = "pen" }
              Rectangle { anchors.centerIn: parent; width: root.drawWidth + 2; height: width; radius: width / 2; color: root.mutedColor }
            }
            FmtSeparator { visible: root.drawing }
            FmtButton { label: strings.t("a11y.zoomOut"); visible: root.drawing && !formatBar.narrow; glyph: "−"; enabled: root.viewScale > root.minZoom; onClicked: root.zoomStep(-1) }
            FmtButton {
              visible: root.drawing && !formatBar.tiny
              width: formatBar.compact ? 38 : 44
              label: strings.t("a11y.zoomReset")
              onClicked: root.resetView()
              Text {
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: Math.round(root.viewScale * 100) + "%"
                color: Color.accent
                font.family: root.fontFamily
                font.pixelSize: 11
              }
            }
            FmtButton { label: strings.t("a11y.zoomIn"); visible: root.drawing && !formatBar.narrow; glyph: "+"; enabled: root.viewScale < root.maxZoom; onClicked: root.zoomStep(1) }
            FmtSeparator { visible: root.drawing }
            FmtButton { visible: root.drawing && !formatBar.narrow; glyph: "󰆏"; label: strings.t("a11y.copyImage"); enabled: root.strokes.length > 0; onClicked: root.copyCanvasImage() }
            FmtButton { label: strings.t("a11y.clear"); visible: root.drawing && !formatBar.tiny; glyph: "󰧧"; enabled: root.strokes.length > 0; onClicked: root.clearDrawing() }
            FmtButton { label: strings.t("a11y.bold"); visible: !root.drawing; glyph: "B"; bold: true; active: editor.cursorSelection.font.bold; onClicked: root.toggleFont("bold") }
            FmtButton { label: strings.t("a11y.italic"); visible: !root.drawing; glyph: "I"; italic: true; active: editor.cursorSelection.font.italic; onClicked: root.toggleFont("italic") }
            FmtButton { label: strings.t("a11y.strike"); visible: !root.drawing; glyph: "S"; strike: true; active: editor.cursorSelection.font.strikeout; onClicked: root.toggleFont("strikeout") }
            FmtButton { label: strings.t("a11y.clearFormat"); visible: !root.drawing; glyph: "󰇾"; onClicked: root.clearFormatting() }
            FmtSeparator { visible: formatBar.showClipboard }
            FmtButton { label: strings.t("a11y.cut"); glyph: ""; visible: formatBar.showClipboard; enabled: editor.selectedText !== ""; onClicked: { editor.cut(); root.markEdited() } }
            FmtButton { label: strings.t("a11y.copy"); glyph: ""; visible: formatBar.showClipboard; enabled: editor.selectedText !== ""; onClicked: editor.copy() }
            FmtButton { label: strings.t("a11y.paste"); glyph: ""; visible: formatBar.showClipboard; onClicked: root.pasteClipboard() }
            FmtSeparator {}
            FmtButton { label: strings.t("a11y.image"); glyph: ""; onClicked: root.pickImage() }
            FmtSeparator { visible: !root.drawing }
            FmtButton { label: strings.t("a11y.smaller"); visible: !root.drawing; glyph: "−"; onClicked: root.sizeStep(-1) }
            Text {
              visible: !root.drawing
              width: root.cursorImageWidth >= 0 ? 44 : formatBar.compact ? 26 : 34
              height: formatBar.compact ? 24 : 28
              horizontalAlignment: Text.AlignHCenter
              verticalAlignment: Text.AlignVCenter
              textFormat: Text.PlainText
              text: root.cursorImageWidth > 0 ? root.cursorImageWidth + "px" : root.cursorImageWidth === 0 ? "auto" : root.settings.fontSize
              color: Color.accent
              font.family: root.fontFamily
              font.pixelSize: 12
            }
            FmtButton { label: strings.t("a11y.bigger"); visible: !root.drawing; glyph: "+"; onClicked: root.sizeStep(1) }
        }
      }

      // ---- Pen colours, above the format bar ----
      Rectangle {
        visible: root.paletteOpen && root.drawing && formatBar.visible
        z: 11
        anchors { bottom: formatBar.top; bottomMargin: 6; horizontalCenter: formatBar.horizontalCenter }
        width: paletteRow.width + 12
        height: paletteRow.height + 12
        radius: Math.min(10, root.radius)
        color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.96)
        border.width: 1
        border.color: root.tint(0.12)
        Row {
          id: paletteRow
          anchors.centerIn: parent
          spacing: 6
          Repeater {
            model: root.settings.penCustom ? root.penColors.concat([root.settings.penCustom]) : root.penColors
            Rectangle {
              required property string modelData
              width: 20; height: 20; radius: 10
              color: root.strokeColor({ c: modelData })
              border.width: root.drawColor === modelData ? 2 : 1
              border.color: root.drawColor === modelData ? root.fgColor : root.tint(0.25)
              MouseArea {
                anchors.fill: parent
                onClicked: { root.drawColor = modelData; if (root.drawTool !== "marker" && root.drawTool !== "text") root.drawTool = "pen"; root.paletteOpen = false; root.focusMain() }
              }
            }
          }
          // Your own colour: #rrggbb, kept in Preferences.
          FindField {
            id: hexInput
            width: 90
            height: 20
            placeholder: "#rrggbb"
            Keys.onPressed: function(event) {
              if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter) return
              var hex = text.trim().replace(/^([0-9a-fA-F]{6})$/, "#$1").toLowerCase()
              if (/^#[0-9a-f]{6}$/.test(hex)) { root.setSetting("penCustom", hex); root.drawColor = hex; root.paletteOpen = false; root.focusMain() }
              event.accepted = true
            }
          }
        }
      }

      // ---- Modal: notes list or guide ----
      Item {
        anchors.fill: parent
        visible: root.modal !== ""

        Rectangle {
          anchors.fill: parent
          color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.45)
          MouseArea { anchors.fill: parent; onClicked: { root.modal = ""; root.focusMain() } }
        }

        Rectangle {
          id: modalPanel
          anchors.centerIn: parent
          width: Math.min(440, parent.width - 2 * root.pad)
          height: Math.min(modalBody.implicitHeight + 36, parent.height - 2 * root.pad)
          radius: Math.min(10, root.radius)
          color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.96)
          border.width: 1
          border.color: root.tint(0.12)
          clip: true
          MouseArea { anchors.fill: parent } // clicks inside don't close it

          Column {
            id: modalBody
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 18 }
            spacing: 10

            Text {
              textFormat: Text.PlainText
              text: root.modal === "welcome" ? strings.t("tour." + (root.tourStep + 1) + ".title")
                  : root.modal === "guide" ? strings.t("guide") : root.modal === "history" ? strings.t("history") : strings.t("notes")
              color: root.fgColor
              font.family: root.fontFamily
              font.pixelSize: 14
              font.bold: true
            }

            Rectangle {
              visible: root.modal === "notes"
              width: parent.width
              height: 28
              radius: Math.min(6, root.radius)
              color: root.tint(0.06)
              TextInput {
                id: notesSearch
                anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                verticalAlignment: TextInput.AlignVCenter
                color: root.fgColor
                selectionColor: Color.accent
                selectedTextColor: root.bgColor
                font.family: root.fontFamily
                font.pixelSize: 12
                clip: true
                text: root.notesQuery
                onTextEdited: root.notesQuery = text
                Keys.onEscapePressed: { root.modal = ""; root.focusMain() }
                Keys.onReturnPressed: if (root.shownEntries.length) root.openEntry(root.shownEntries[0])
                Keys.onEnterPressed: if (root.shownEntries.length) root.openEntry(root.shownEntries[0])
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: !parent.text
                  textFormat: Text.PlainText
                  text: strings.t("search")
                  color: root.mutedColor
                  font: parent.font
                }
              }
            }

            Text {
              visible: root.modal === "history"
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: root.historyEntries.length ? strings.t("history.hint") : strings.t("history.none")
              color: root.mutedColor
              font.family: root.fontFamily
              font.pixelSize: 11
            }
            ListView {
              id: historyView
              visible: root.modal === "history" && root.historyEntries.length > 0
              width: parent.width
              height: visible ? Math.min(contentHeight, modalPanel.parent.height - 2 * root.pad - 36 - 60) : 0
              clip: true
              spacing: 2
              boundsBehavior: Flickable.StopAtBounds
              model: root.historyEntries
              delegate: LinkRow {
                required property var modelData
                width: historyView.width
                label: modelData.name
                onClicked: root.restoreSnapshot(modelData.path)
              }
            }

            ListView {
              id: notesView
              visible: root.modal === "notes"
              width: parent.width
              height: visible ? Math.max(30, Math.min(contentHeight, modalPanel.parent.height - 2 * root.pad - 36 - 30)) : 0
              clip: true
              spacing: 2
              boundsBehavior: Flickable.StopAtBounds
              model: root.shownEntries
              delegate: Rectangle {
                required property var modelData
                width: notesView.width
                height: 30
                radius: Math.min(6, root.radius)
                color: rowMouse.containsMouse ? root.tint(0.07) : "transparent"
                Text {
                  anchors { left: parent.left; leftMargin: 8; right: tag.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                  elide: Text.ElideRight
                  textFormat: Text.PlainText
                  text: modelData.name
                  color: modelData.trashed ? root.mutedColor : root.fgColor
                  font.family: root.fontFamily
                  font.pixelSize: 12
                }
                Text {
                  id: tag
                  anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
                  textFormat: Text.PlainText
                  text: modelData.tabIndex >= 0 ? strings.t("tagOpen") : modelData.trashed ? strings.t("tagClosed") : ""
                  color: modelData.tabIndex === root.current ? Color.accent : root.tint(0.35)
                  font.family: root.fontFamily
                  font.pixelSize: 10
                }
                MouseArea { id: rowMouse; anchors.fill: parent; hoverEnabled: true; onClicked: root.openEntry(modelData) }
              }
            }

            // Welcome tour: one short page per step, with dots, Back / Next and Skip.
            Text {
              visible: root.modal === "welcome"
              width: parent.width
              wrapMode: Text.Wrap
              lineHeight: 1.25
              textFormat: Text.PlainText
              text: root.modal === "welcome" ? strings.t("tour." + (root.tourStep + 1) + ".text") : ""
              color: root.fgColor
              font.family: root.fontFamily
              font.pixelSize: 12
            }
            Item {
              visible: root.modal === "welcome"
              width: parent.width
              height: visible ? 30 : 0
              Row {
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6
                Repeater {
                  model: root.tourSteps
                  Rectangle {
                    required property int index
                    width: 6; height: 6; radius: 3
                    color: index === root.tourStep ? Color.accent : root.tint(0.2)
                  }
                }
              }
              Row {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                spacing: 4
                TextButton { visible: root.tourStep < root.tourSteps - 1; label: strings.t("tour.skip"); onClicked: { root.modal = ""; root.focusMain() } }
                TextButton { visible: root.tourStep > 0; label: strings.t("tour.back"); onClicked: root.tourStep-- }
                TextButton {
                  primary: true
                  label: root.tourStep < root.tourSteps - 1 ? strings.t("tour.next") : strings.t("tour.done")
                  onClicked: root.tourNext()
                }
              }
            }

            // Scrolls when the window is too short for the whole guide.
            Flickable {
              visible: root.modal === "guide"
              width: parent.width
              height: visible ? Math.min(guideColumn.implicitHeight, modalPanel.parent.height - 2 * root.pad - 36 - 30) : 0
              contentHeight: guideColumn.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              Column {
                id: guideColumn
                width: parent.width
                Repeater {
                  model: root.modal === "guide" ? root.guideRows : []
                  Item {
                    required property var modelData
                    width: guideColumn.width
                    height: Math.max(20, guideText.implicitHeight + 6)
                    Text {
                      width: 130
                      elide: Text.ElideRight
                      textFormat: Text.PlainText
                      text: modelData[0].indexOf("guide.") === 0 ? strings.t(modelData[0]) : modelData[0]
                      color: Color.accent
                      font.family: root.fontFamily
                      font.pixelSize: 11
                    }
                    Text {
                      id: guideText
                      x: 140
                      width: parent.width - 140
                      wrapMode: Text.Wrap
                      textFormat: Text.PlainText
                      text: strings.t(modelData[1])
                      color: root.fgColor
                      font.family: root.fontFamily
                      font.pixelSize: 11
                    }
                  }
                }
              }
            }
          }
        }
      }

      // ---- Resize from any edge or corner: the compositor resizes the window ----
      ResizeEdge { edges: Qt.TopEdge | Qt.LeftEdge; x: 0; y: 0; width: 14; height: 14; shape: Qt.SizeFDiagCursor }
      ResizeEdge { edges: Qt.TopEdge | Qt.RightEdge; x: parent.width - 14; y: 0; width: 14; height: 14; shape: Qt.SizeBDiagCursor }
      ResizeEdge { edges: Qt.BottomEdge | Qt.LeftEdge; x: 0; y: parent.height - 14; width: 14; height: 14; shape: Qt.SizeBDiagCursor }
      ResizeEdge { edges: Qt.BottomEdge | Qt.RightEdge; x: parent.width - 14; y: parent.height - 14; width: 14; height: 14; shape: Qt.SizeFDiagCursor }
      ResizeEdge { edges: Qt.TopEdge; x: 14; y: 0; width: notch.x - 14; height: 5; shape: Qt.SizeVerCursor }
      ResizeEdge { edges: Qt.TopEdge; x: notch.x + notch.width; y: 0; width: parent.width - x - 14; height: 5; shape: Qt.SizeVerCursor }
      ResizeEdge { edges: Qt.BottomEdge; x: 14; y: parent.height - 5; width: parent.width - 28; height: 5; shape: Qt.SizeVerCursor }
      ResizeEdge { edges: Qt.LeftEdge; x: 0; y: 14; width: 5; height: parent.height - 28; shape: Qt.SizeHorCursor }
      ResizeEdge { edges: Qt.RightEdge; x: parent.width - 5; y: 14; width: 5; height: parent.height - 28; shape: Qt.SizeHorCursor }

      // A left click outside an open popover closes it, then carries on to
      // whatever was clicked.
      MouseArea {
        anchors.fill: parent
        z: 10
        visible: root.settingsOpen || root.plusMenuOpen || root.paletteOpen
        onPressed: function(m) { root.settingsOpen = false; root.plusMenuOpen = false; root.paletteOpen = false; m.accepted = false }
      }

      // ---- New tab menu: right-click + ----
      Rectangle {
        visible: root.plusMenuOpen
        z: 11
        x: Math.min(topBar.x + plusButton.x, parent.width - width - 8)
        y: topBar.y + topBar.height + 4
        width: 160
        height: plusColumn.implicitHeight + 12
        radius: Math.min(8, root.radius)
        color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.96)
        border.width: 1
        border.color: root.tint(0.12)
        Column {
          id: plusColumn
          anchors { fill: parent; margins: 6 }
          LinkRow { label: strings.t("newNote"); onClicked: { root.plusMenuOpen = false; root.newTab(false); Qt.callLater(root.focusMain) } }
          LinkRow { label: strings.t("newDrawing"); onClicked: { root.plusMenuOpen = false; root.newTab(true); Qt.callLater(root.focusMain) } }
        }
      }

      // ---- Settings popover: right-click the notch (or Ctrl+,) ----
      // Two tabs: General (actions) and Preferences (how it looks and behaves).
      Rectangle {
        id: settingsPanel
        visible: root.settingsOpen
        z: 11
        anchors { top: notch.bottom; horizontalCenter: parent.horizontalCenter; topMargin: 4 }
        width: 300
        height: Math.min(settingsTabs.height + settingsColumn.implicitHeight + 34, parent.height - notch.height - 12)
        radius: Math.min(8, root.radius)
        color: Qt.rgba(root.bgColor.r, root.bgColor.g, root.bgColor.b, 0.94)
        border.width: 1
        border.color: root.tint(0.12)

        Row {
          id: settingsTabs
          anchors { top: parent.top; left: parent.left; margins: 12 }
          spacing: 4
          TextButton { label: strings.t("tab.general"); primary: root.settingsTab === "general"; onClicked: root.settingsTab = "general" }
          TextButton { label: strings.t("tab.prefs"); primary: root.settingsTab === "prefs"; onClicked: root.settingsTab = "prefs" }
        }

        Flickable {
          anchors { top: settingsTabs.bottom; left: parent.left; right: parent.right; bottom: parent.bottom; margins: 12; topMargin: 10 }
          contentHeight: settingsColumn.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: settingsColumn
            width: parent.width
            spacing: 6

            // Preferences
            Item {
              visible: root.settingsTab === "prefs"
              width: parent.width
              height: 26
              Text {
                anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                textFormat: Text.PlainText
                text: strings.t("key.shortcut")
                color: root.fgColor
                font.family: root.fontFamily
                font.pixelSize: 12
              }
              Row {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                spacing: 6
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: root.keyCapture ? strings.t("key.press") : (root.shortcutLabel || strings.t("key.none"))
                  color: Color.accent
                  font.family: root.fontFamily
                  font.pixelSize: 12
                }
                TextButton {
                  label: root.keyCapture ? strings.t("key.cancel") : strings.t("key.change")
                  enabled: !shortcutProc.running
                  onClicked: { root.keyCapture = !root.keyCapture; root.keyStatus = root.keyCapture ? strings.t("key.hint") : ""; root.focusMain() }
                }
              }
            }
            Text {
              visible: root.settingsTab === "prefs" && root.keyStatus !== ""
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.PlainText
              text: root.keyStatus
              color: root.mutedColor
              font.family: root.fontFamily
              font.pixelSize: 11
            }
            SettingRow {
              visible: root.settingsTab === "prefs"
              label: strings.t("fontSize")
              value: root.settings.fontSize + "px"
              onDecrease: root.setSetting("fontSize", Math.max(10, root.settings.fontSize - 1))
              onIncrease: root.setSetting("fontSize", Math.min(40, root.settings.fontSize + 1))
            }
            SettingRow {
              visible: root.settingsTab === "prefs"
              label: strings.t("opacity")
              value: Math.round(root.settings.opacity * 100) + "%"
              onDecrease: root.setSetting("opacity", Math.max(0.1, Math.round(root.settings.opacity * 20 - 1) / 20))
              onIncrease: root.setSetting("opacity", Math.min(1, Math.round(root.settings.opacity * 20 + 1) / 20))
            }
            SettingRow {
              visible: root.settingsTab === "prefs"
              label: strings.t("corners")
              value: root.radius + "px"
              onDecrease: root.setSetting("radius", Math.max(0, root.radius - 2))
              onIncrease: root.setSetting("radius", Math.min(40, root.radius + 2))
            }
            SettingRow {
              visible: root.settingsTab === "prefs"
              label: strings.t("theme")
              value: strings.t("theme." + root.theme)
              readonly property var order: ["auto", "dark", "light"]
              onDecrease: root.setSetting("theme", order[(order.indexOf(root.theme) + 2) % 3])
              onIncrease: root.setSetting("theme", order[(order.indexOf(root.theme) + 1) % 3])
            }
            Rectangle { visible: root.settingsTab === "prefs"; width: parent.width; height: 1; color: root.tint(0.08) }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("pref.barIcon"); key: "barIcon" }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("dots"); key: "dots" }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("pref.narrow"); key: "narrow" }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("pref.wordCount"); key: "wordCount" }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("pref.hideOnBlur"); key: "hideOnBlur" }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("pref.newOnOpen"); key: "newOnOpen" }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("pref.confirmClose"); key: "confirmClose" }
            ToggleRow { visible: root.settingsTab === "prefs"; label: strings.t("pref.autoClean"); key: "autoClean" }

            // General
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("newNote"); onClicked: { root.settingsOpen = false; root.newTab(false); Qt.callLater(root.focusMain) } }
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("newDrawing"); onClicked: { root.settingsOpen = false; root.newTab(true); Qt.callLater(root.focusMain) } }
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("notes"); onClicked: root.showNotes() }
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("history"); onClicked: root.showHistory() }
            LinkRow {
              visible: root.settingsTab === "general"
              label: root.cleanupResult || (root.cleanupConfirm ? strings.t("cleanupConfirm") : strings.t("cleanup"))
              onClicked: if (root.cleanupConfirm) root.cleanUp(); else if (!cleanupProc.running && !cleanupWait.running) { root.cleanupResult = ""; root.cleanupConfirm = true }
            }
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("openFolder"); onClicked: { root.settingsOpen = false; Quickshell.execDetached(["xdg-open", root.notesDir]) } }
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("resetWindow"); onClicked: { root.settingsOpen = false; root.resetGeometry() } }
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("guide"); onClicked: { root.settingsOpen = false; root.modal = "guide" } }
            LinkRow { visible: root.settingsTab === "general"; label: strings.t("tour"); onClicked: root.showTour() }
          }
        }
      }
    }
  }

  // ---- Small components ----
  component IconButton: Rectangle {
    id: btn
    property string glyph
    property string label: ""
    Accessible.role: Accessible.Button
    Accessible.name: label || glyph
    Accessible.onPressAction: btn.clicked()
    property bool active: false
    signal clicked()
    signal rightClicked()
    width: 28; height: 28
    radius: Math.min(6, root.radius)
    color: active || btnMouse.containsMouse ? root.tint(0.08) : "transparent"
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: btn.glyph
      color: btn.active ? Color.accent : root.mutedColor
      font.family: root.fontFamily
      font.pixelSize: 14
    }
    MouseArea {
      id: btnMouse
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      onClicked: function(m) { if (m.button === Qt.RightButton) btn.rightClicked(); else btn.clicked() }
    }
  }

  component SettingRow: Item {
    id: row
    property string label
    property string value
    signal decrease()
    signal increase()
    width: parent ? parent.width : 0
    height: 26
    Text {
      anchors { left: parent.left; verticalCenter: parent.verticalCenter }
      textFormat: Text.PlainText
      text: row.label
      color: root.fgColor
      font.family: root.fontFamily
      font.pixelSize: 12
    }
    Row {
      anchors { right: parent.right; verticalCenter: parent.verticalCenter }
      spacing: 2
      IconButton { glyph: "‹"; label: row.label + ": " + strings.t("a11y.less"); onClicked: row.decrease() }
      Text {
        width: 44
        anchors.verticalCenter: parent.verticalCenter
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: row.value
        color: Color.accent
        font.family: root.fontFamily
        font.pixelSize: 12
      }
      IconButton { glyph: "›"; label: row.label + ": " + strings.t("a11y.more"); onClicked: row.increase() }
    }
  }

  component FmtButton: Rectangle {
    id: tb
    property string glyph
    property string label: ""
    Accessible.role: Accessible.Button
    Accessible.name: label || glyph
    Accessible.onPressAction: if (tb.enabled) tb.clicked()
    property bool active: false
    property bool bold: false
    property bool italic: false
    property bool strike: false
    signal clicked()
    width: formatBar.compact ? 24 : 28
    height: formatBar.compact ? 24 : 28
    radius: Math.min(6, root.radius)
    opacity: enabled ? 1 : 0.35
    color: active ? root.tint(0.12) : (tbMouse.containsMouse ? root.tint(0.07) : "transparent")
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: tb.glyph
      color: tb.active ? Color.accent : root.fgColor
      font.family: root.fontFamily
      font.pixelSize: 13
      font.bold: tb.bold
      font.italic: tb.italic
      font.strikeout: tb.strike
    }
    MouseArea {
      id: tbMouse
      anchors.fill: parent
      hoverEnabled: true
      onClicked: { if (tb.enabled) tb.clicked(); root.focusMain() }
    }
  }

  component FmtSeparator: Item {
    width: formatBar.compact ? 5 : 9
    height: formatBar.compact ? 24 : 28
    Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: root.tint(0.12) }
  }

  component ResizeEdge: Item {
    id: edge
    property int edges
    property int shape
    HoverHandler { cursorShape: edge.shape }
    DragHandler {
      target: null
      dragThreshold: 0
      onActiveChanged: if (active) edge.Window.window.startSystemResize(edge.edges)
    }
  }

  component FindField: Rectangle {
    id: ff
    property alias text: ffInput.text
    property string placeholder
    signal textEdited()
    function selectAll() { ffInput.selectAll() }
    function focusInput() { ffInput.forceActiveFocus() }
    height: 26
    radius: Math.min(6, root.radius)
    color: root.tint(0.06)
    TextInput {
      id: ffInput
      anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
      verticalAlignment: TextInput.AlignVCenter
      clip: true
      color: root.fgColor
      selectionColor: Color.accent
      selectedTextColor: root.bgColor
      selectByMouse: true
      font.family: root.fontFamily
      font.pixelSize: 12
      onTextEdited: ff.textEdited()
      Keys.forwardTo: [ff]   // the field's own Keys handler (set where it's used) sees keys first
      Text {
        anchors.verticalCenter: parent.verticalCenter
        visible: !parent.text
        textFormat: Text.PlainText
        text: ff.placeholder
        color: root.mutedColor
        font: parent.font
      }
    }
  }

  component ToggleRow: Item {
    id: trow
    property string label
    property string key          // the boolean setting it switches
    Accessible.role: Accessible.CheckBox
    Accessible.name: label
    Accessible.checkable: true
    Accessible.checked: on
    Accessible.onToggleAction: root.setSetting(key, !on)
    Accessible.onPressAction: root.setSetting(key, !on)
    readonly property bool on: !!root.settings[key]
    width: parent ? parent.width : 0
    height: 26
    Text {
      anchors { left: parent.left; right: knobTrack.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: trow.label
      color: root.fgColor
      font.family: root.fontFamily
      font.pixelSize: 12
    }
    Rectangle {
      id: knobTrack
      anchors { right: parent.right; rightMargin: 4; verticalCenter: parent.verticalCenter }
      width: 30; height: 16; radius: 8
      color: trow.on ? Color.accent : root.tint(0.15)
      Rectangle {
        width: 12; height: 12; radius: 6
        anchors.verticalCenter: parent.verticalCenter
        x: trow.on ? parent.width - width - 2 : 2
        color: trow.on ? root.bgColor : root.fgColor
        Behavior on x { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
      }
    }
    MouseArea { anchors.fill: parent; onClicked: root.setSetting(trow.key, !trow.on) }
  }

  component TextButton: Rectangle {
    id: tbtn
    property string label
    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: tbtn.clicked()
    property bool primary: false
    signal clicked()
    width: tbtnText.implicitWidth + 20
    height: 26
    radius: Math.min(6, root.radius)
    color: primary ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, tbtnMouse.containsMouse ? 0.3 : 0.2)
                   : (tbtnMouse.containsMouse ? root.tint(0.08) : "transparent")
    Text {
      id: tbtnText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: tbtn.label
      color: tbtn.primary ? Color.accent : root.mutedColor
      font.family: root.fontFamily
      font.pixelSize: 12
    }
    MouseArea { id: tbtnMouse; anchors.fill: parent; hoverEnabled: true; onClicked: tbtn.clicked() }
  }

  component LinkRow: Rectangle {
    id: link
    property string label
    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: link.clicked()
    signal clicked()
    width: parent ? parent.width : 0
    height: 26
    radius: Math.min(6, root.radius)
    color: linkMouse.containsMouse ? root.tint(0.06) : "transparent"
    Text {
      anchors { left: parent.left; leftMargin: 6; verticalCenter: parent.verticalCenter }
      textFormat: Text.PlainText
      text: link.label
      color: linkMouse.containsMouse ? Color.accent : root.fgColor
      font.family: root.fontFamily
      font.pixelSize: 12
    }
    MouseArea { id: linkMouse; anchors.fill: parent; hoverEnabled: true; onClicked: link.clicked() }
  }
}
