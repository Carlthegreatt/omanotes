import QtQuick
import Quickshell
import Quickshell.Io
import QtQuick.Dialogs
import qs.Commons
import qs.Commons as Commons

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
Item {
  id: root

  property var shell: null
  property var manifest: null
  property bool opened: false

  readonly property string home: Quickshell.env("HOME") || ""
  readonly property string notesDir: home + "/Documents/Notes/Scratchpad"
  readonly property string trashDir: notesDir + "/.trash"
  readonly property string indexPath: notesDir + "/.scratchpad.json"
  readonly property string legacyPath: home + "/.local/state/omarchy/carl.notes.json"

  // x/y < 0 means "centre on the screen".
  readonly property var defaults: ({ fontSize: 16, opacity: 0.55, radius: 14, paper: "dots", toolbar: false, x: -1, y: -1, w: 760, h: 480 })
  readonly property var papers: ["blank", "lines", "grid", "dots"]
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
  property string modal: ""         // "", "notes" or "guide"
  property var noteEntries: []      // for the notes list: { name, path, trashed, tabIndex }
  readonly property bool isSaved: loaded && saveError === "" && pendingWrites === 0 && !saveTimer.running
  property int confirmCloseIndex: -1
  property bool editorDirty: false  // the editor changed since its text was last copied into the tab
  property bool loadingText: false  // set while showCurrent() fills the editor


  readonly property int radius: settings.radius
  readonly property string fontFamily: Style.font.family
  readonly property color fg: Color.foreground
  function tint(a) { return Qt.rgba(fg.r, fg.g, fg.b, a) }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Shell contract ----------------------------------------------------
  // Payload may name a modal to show: omarchy-shell shell summon carl.notes '{"modal":"guide"}'.
  function open(payloadJson) {
    opened = true
    try {
      var m = JSON.parse(payloadJson || "{}").modal
      if (m === "notes") showNotes()
      else if (m === "guide") { settingsOpen = false; modal = "guide" }
      else if (m === "format") setSetting("toolbar", true)
    } catch (e) {}
    if (mapped) return
    placeProc.command = ["hyprctl", "eval", placementLua()]
    placeProc.running = true
    mapFallback.restart()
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
    if (shell && typeof shell.hide === "function") shell.hide((manifest && manifest.id) || "carl.notes")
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
    if (!tabs.some(function(t) { return notesDir + "/" + t.file === path })) removeFile(path)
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
    fv.saved.connect(function() { fv.destroy(); if (op.after) op.after(); done() })
    fv.saveFailed.connect(function(error) {
      saveError = strings.t("saveError").arg(path)
      fv.destroy()
      done()
    })
    fv.setText(op.text)
  }

  Component { id: rmComp; Process {} }

  // ---- Markdown ------------------------------------------------------------
  // The editor writes Markdown one block at a time: Qt's own writer drops empty
  // paragraphs, so a blank line is saved as "&nbsp;" and survives a reload.
  TextEdit { id: conv; visible: false; textFormat: TextEdit.RichText; font.family: "sans-serif" }

  // Fonts come from the editor, never from the document: a font name left in
  // the HTML would show the wrong font, or make the writer emit code spans.
  function cleanHtml(html) { return html.replace(/<body[^>]*>/, "<body>").replace(/font-family:[^;"]*;?/g, "") }

  // Qt draws links dark blue; show them in the theme accent instead (Markdown doesn't keep colours).
  function themeLinks(html) { return html.replace(/(<a [^>]*>\s*<span style="[^"]*?)color:#[0-9a-fA-F]{6}/g, "$1color:" + Color.accent) }

  function markdownToHtml(md) {
    conv.textFormat = TextEdit.MarkdownText
    conv.text = md
    conv.textFormat = TextEdit.RichText
    // No space between paragraphs: one line per paragraph, single-spaced like
    // a plain note, so every line sits on the paper's line height.
    var html = cleanHtml(conv.text).replace(/margin-top:\d+px;/g, "margin-top:0px;").replace(/margin-bottom:\d+px;/g, "margin-bottom:0px;")
    conv.text = ""
    return html
  }

  function serialize() {
    conv.textFormat = TextEdit.RichText
    conv.text = cleanHtml(editor.text)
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
    return out.length ? out.join("\n\n") + "\n" : ""
  }

  function escapeHtml(t) { return String(t).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;") }

  // A note from before formatting: every line becomes its own paragraph and
  // characters Markdown would treat as formatting are escaped.
  function plainToMarkdown(text) {
    return String(text || "").split("\n").map(function(line) {
      return line.trim() === "" ? "&nbsp;" : line.replace(/([\\`*_{}\[\]<>()#+\-.!|~])/g, "\\$1")
    }).join("\n\n").replace(/(\n\n&nbsp;)+$/, "") + "\n"
  }

  // First line of a note as plain text, for tab titles and file names.
  function firstLine(index) {
    revision // dependency
    var tab = tabs[index]
    if (!tab) return ""
    if (index === current && loaded) {
      var blocks = editor.getText(0, Math.min(editor.length, 400)).split(" ")
      for (var b = 0; b < blocks.length; b++) {
        var t = blocks[b].replace(/[ ￼]/g, "").trim()
        if (t) return t
      }
      return ""
    }
    return markdownFirstLine(tab.md ? tab.text : plainToMarkdown(tab.text))
  }

  function markdownFirstLine(md) {
    var lines = String(md || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].replace(/&nbsp;/g, "").replace(/!\[[^\]]*\]\([^)]*\)/g, "")
        .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1").replace(/^\s*(#+|[-*+]|\d+\.)\s+/, "")
        .replace(/(\*\*|__|~~|\*|_|`)/g, "").replace(/\\(.)/g, "$1").trim()
      if (line) return line
    }
    return ""
  }

  // The file is named after the note's first line, made safe for a file name.
  function baseName(line) {
    line = String(line || "").replace(/[\/\\:*?"<>|\x00-\x1f]/g, "").replace(/^\.+/, "").replace(/\s+/g, " ").trim()
    // Keep names short: cut at the last word break before 32 characters.
    if (line.length > 32) {
      var cutAt = line.lastIndexOf(" ", 32)
      line = line.slice(0, cutAt > 12 ? cutAt : 32).trim()
    }
    return line || strings.t("untitled")
  }

  // `base`.md, or `base` 2.md, 3… when another tab already uses the name.
  function uniqueName(base, skip, list) {
    var taken = function(name) {
      return list.some(function(t, i) { return i !== skip && t.file.toLowerCase() === name.toLowerCase() })
    }
    var name = base + ".md", n = 2
    while (taken(name)) name = base + " " + (n++) + ".md"
    return name
  }

  function makeTab(text) {
    var tab = { file: "", text: text || "", cursor: 0, dirty: !!text, onDisk: false, md: true }
    tab.file = uniqueName(baseName(markdownFirstLine(tab.text)), -1, tabs)
    return tab
  }

  // Settings come from a file on disk and some end up in Lua and font sizes,
  // so every number is checked to be finite and in range.
  readonly property var limits: ({ fontSize: [10, 40], opacity: [0.1, 1], radius: [0, 40], x: [-1, 100000], y: [-1, 100000], w: [360, 10000], h: [220, 10000] })
  function sanitizeSettings(raw) {
    var s = {}
    for (var k in defaults) {
      var v = raw ? raw[k] : undefined
      if (typeof v !== typeof defaults[k] || (typeof v === "number" && !isFinite(v))) v = defaults[k]
      if (limits[k]) v = Math.round(Math.max(limits[k][0], Math.min(limits[k][1], v)) * 100) / 100
      if (k === "paper" && papers.indexOf(v) < 0)
        v = raw && raw.dots === false ? "blank" : defaults.paper // older settings had dots on/off
      s[k] = v
    }
    return s
  }

  // The folder must exist before anything is read or written; then list the
  // notes on disk so none is lost if the index is missing or out of date.
  Process {
    command: ["mkdir", "-p", root.trashDir]
    running: true
    onExited: listProc.running = true
  }
  Process {
    id: listProc
    command: ["find", root.notesDir, "-maxdepth", "1", "-type", "f", "-name", "*.md", "-printf", "%f\\n"]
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
    var add = function(file, cursor, md) {
      // Only plain names inside the folder; never follow a path out of it.
      if (!file || file.indexOf("/") >= 0 || seen[file]) return
      seen[file] = true
      list.push({ file: file, text: readFile(notesDir + "/" + file), cursor: cursor | 0, dirty: false, onDisk: !!onDisk[file], md: md })
    }
    // Notes listed without `md` were saved before formatting existed: plain text.
    if (parsed && Array.isArray(parsed.tabs))
      for (var i = 0; i < parsed.tabs.length; i++) if (parsed.tabs[i]) add(String(parsed.tabs[i].file || ""), parsed.tabs[i].cursor, parsed.tabs[i].md === true)
    // Notes on disk the index doesn't list (index lost, or a file dropped in) still open as tabs.
    for (var k = 0; k < filesOnDisk.length; k++) add(filesOnDisk[k], 0, true)

    // First run only (no index, no notes yet): bring over the old single-file store.
    if (!parsed && list.length === 0) {
      try {
        var legacy = JSON.parse(readFile(legacyPath))
        for (var j = 0; legacy && Array.isArray(legacy.tabs) && j < legacy.tabs.length; j++) {
          var text = String((legacy.tabs[j] && legacy.tabs[j].text) || "")
          if (text) list.push({ file: "note-migrated-" + (j + 1) + ".md", text: text, cursor: 0, dirty: true, onDisk: false, md: false })
        }
        parsed = { current: legacy.current, settings: legacy.settings }
      } catch (e) {}
    }
    if (list.length === 0) list.push(makeTab(""))
    tabs = list
    current = Math.max(0, Math.min(list.length - 1, (parsed && parsed.current) | 0))
    settings = sanitizeSettings(parsed && parsed.settings)
    loaded = true
    showCurrent()
    save()
  }

  // Copy the editor's Markdown into the current tab (only when it changed).
  function syncCurrent() {
    if (!loaded || !editorDirty || !tabs[current]) return
    editorDirty = false
    var md = serialize()
    if (md !== tabs[current].text) { tabs[current].text = md; tabs[current].dirty = true }
    tabs[current].md = true
  }

  function save() {
    saveTimer.stop()
    if (!loaded) return
    syncCurrent()
    saveError = ""
    var index = []
    var renamed = false
    for (var i = 0; i < tabs.length; i++) {
      var tab = tabs[i], old = null
      var want = uniqueName(baseName(firstLine(i)), i, tabs)
      if (want !== tab.file) {
        // A rename that only changes letter case writes in place, so the old copy isn't deleted.
        if (tab.onDisk && want.toLowerCase() !== tab.file.toLowerCase()) old = notesDir + "/" + tab.file
        if (tab.onDisk) tab.dirty = true
        tab.file = want
        renamed = true
      }
      if (tab.dirty) {
        writeFile(notesDir + "/" + tab.file, tab.text, old ? (function(path) { return function() { removeIfUnused(path) } })(old) : null)
        tab.dirty = false
        tab.onDisk = true
      }
      index.push({ file: tab.file, cursor: i === current ? editor.cursorPosition : tab.cursor, md: tab.md })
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
    if (!tab.md) {
      // First time a plain note is shown: convert it, and rewrite the file as Markdown.
      tab.text = plainToMarkdown(tab.text)
      tab.md = true
      tab.dirty = true
      scheduleSave()
    }
    loadingText = true
    editor.text = themeLinks(markdownToHtml(tab.text))
    loadingText = false
    editorDirty = false
    editor.cursorPosition = Math.min(tab.cursor, editor.length)
    revision++
  }

  function title(index) {
    var line = firstLine(index)
    if (!line) return strings.t("untitled")
    return line.length > 20 ? line.slice(0, 19) + "…" : line
  }

  function selectTab(index) {
    if (index < 0 || index >= tabs.length || index === current) return
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    current = index
    confirmCloseIndex = -1
    showCurrent()
    scheduleSave()
  }

  function newTab() {
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    tabs = tabs.concat([makeTab("")])
    current = tabs.length - 1
    showCurrent()
    scheduleSave()
    tabList.positionViewAtEnd()
  }

  // A tab with text needs a second click/press to close. Its file goes to
  // .trash rather than being deleted, and Ctrl+Shift+T brings it back.
  function closeTab(index) {
    syncCurrent()
    var tab = tabs[index]
    if (tab.text.trim() !== "" && confirmCloseIndex !== index) {
      confirmCloseIndex = index
      return
    }
    confirmCloseIndex = -1
    // Write the latest text straight into .trash, then drop the original
    // (queued behind any write still in flight for it).
    tab.dirty = false
    var original = notesDir + "/" + tab.file
    if (tab.text.trim() !== "") {
      var stamp = Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss")
      writeFile(trashDir + "/" + tab.file.replace(/\.md$/, " ~" + stamp + ".md"), tab.text,
                tab.onDisk ? function() { removeIfUnused(original) } : null)
      closedStack = closedStack.concat([{ text: tab.text, cursor: tab.cursor }])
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
    var tab = makeTab(last.text)
    tab.cursor = last.cursor
    tabs = tabs.concat([tab])
    current = tabs.length - 1
    showCurrent()
    scheduleSave()
  }

  // ---- Notes list (Ctrl+O) ----------------------------------------------
  function showNotes() {
    settingsOpen = false
    modal = "notes"
    noteEntries = []
    notesListProc.running = true
  }

  Process {
    id: notesListProc
    command: ["find", root.notesDir, root.trashDir, "-maxdepth", "1", "-type", "f", "-name", "*.md", "-printf", "%T@\\t%h\\t%f\\n"]
    stdout: StdioCollector {
      onStreamFinished: {
        var rows = text.split("\n").filter(function(r) { return r !== "" }).map(function(r) {
          var p = r.split("\t")
          return { time: Number(p[0]), dir: p[1], file: p[2] }
        })
        rows.sort(function(a, b) { return b.time - a.time })
        var out = []
        // Open tabs first, in tab order; then other notes in the folder; then closed ones, newest first.
        for (var i = 0; i < root.tabs.length; i++) out.push({ name: root.title(i), path: "", trashed: false, tabIndex: i })
        for (var pass = 0; pass < 2; pass++) {
          for (var k = 0; k < rows.length; k++) {
            var trashed = rows[k].dir === root.trashDir
            if (trashed !== (pass === 1)) continue
            if (!trashed && root.tabs.some(function(t) { return t.file === rows[k].file })) continue
            var path = rows[k].dir + "/" + rows[k].file
            // Show the note's first line; older notes were saved under generated names.
            out.push({ name: root.baseName(root.markdownFirstLine(root.readFile(path))), path: path, trashed: trashed, tabIndex: -1 })
          }
        }
        root.noteEntries = out
      }
    }
  }

  function openEntry(entry) {
    modal = ""
    if (entry.tabIndex >= 0) { selectTab(entry.tabIndex); editor.forceActiveFocus(); return }
    if (!entry.path) return
    var text = readFile(entry.path)
    syncCurrent()
    tabs[current].cursor = editor.cursorPosition
    var tab
    if (entry.trashed) {
      // Restore: write it back into the folder, then drop the closed copy.
      tab = makeTab(text)
      tab.dirty = false
      tab.onDisk = true
      writeFile(notesDir + "/" + tab.file, text, function() { removeFile(entry.path) })
    } else {
      tab = { file: entry.path.slice(notesDir.length + 1), text: text, cursor: 0, dirty: false, onDisk: true, md: true }
    }
    tabs = tabs.concat([tab])
    current = tabs.length - 1
    showCurrent()
    scheduleSave()
    editor.forceActiveFocus()
  }

  // ---- Formatting (right-click bar, Ctrl+B / Ctrl+I) ------------------------
  function markEdited() {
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

  function pickImage() {
    insertPos = editor.cursorPosition
    imagePicker.open()
  }

  FileDialog {
    id: imagePicker
    title: strings.t("fmt.image")
    fileMode: FileDialog.OpenFile
    nameFilters: [strings.t("imageFiles") + " (*.png *.jpg *.jpeg *.gif *.webp *.bmp)"]
    currentFolder: "file://" + root.home + "/Pictures"
    onAccepted: {
      var src = decodeURIComponent(String(selectedFile).replace(/^file:\/\//, ""))
      root.pendingImage = "images/" + Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss-zzz") + ".png"
      copyImage.command = ["sh", "-c", 'mkdir -p "$(dirname "$2")" && magick "$1" -resize "720x>" "$2"',
                           "sh", src, root.notesDir + "/" + root.pendingImage]
      copyImage.running = true
    }
  }

  Process {
    id: copyImage
    onExited: function(code) {
      if (code !== 0) { root.saveError = strings.t("imageError"); return }
      // Paragraph separators put the image on a line of its own.
      editor.insert(Math.min(root.insertPos, editor.length),
                    " <img src=\"" + root.escapeHtml(encodeURI(root.pendingImage)) + "\" alt=\"image\"> ")
      root.markEdited()
      editor.forceActiveFocus()
    }
  }

  // ---- Guide (F1) ---------------------------------------------------------
  readonly property var guideRows: [
    ["Super+Z", "guide.toggle"], ["Esc", "guide.hide"],
    ["Ctrl+T", "guide.new"], ["Ctrl+W", "guide.close"], ["Ctrl+Shift+T", "guide.reopen"],
    ["Ctrl+Tab", "guide.next"], ["Ctrl+1–9", "guide.jump"], ["Ctrl+O", "guide.notes"],
    ["Ctrl+= / − / 0", "guide.zoom"], ["Ctrl+S", "guide.save"], ["Ctrl+,", "guide.settings"], ["F1", "guide.guide"],
    ["Ctrl+Z / Ctrl+Shift+Z", "guide.undo"], ["Ctrl+B / Ctrl+I", "guide.boldItalic"], ["guide.ctrlClickKey", "guide.ctrlClick"],
    ["guide.notchKey", "guide.notch"], ["guide.rightKey", "guide.right"], ["guide.notchMiddleKey", "guide.notchMiddle"],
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
  // rule in ~/.config/hypr/looknfeel.lua), so Hyprland moves and resizes it.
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
    return 'local rule = { match = { title = "^carl-notes$" }, rounding = ' + radius + ' }\n'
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
      Qt.callLater(function() { editor.forceActiveFocus() })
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
      color: Qt.rgba(Color.background.r, Color.background.g, Color.background.b, root.settings.opacity)
      clip: true

      // Paper: blank, ruled lines, grid or dots. Spaced at the text's own line
      // height and scrolled with it, so each line of text sits on a rule.
      TextEdit {
        id: lineProbe
        visible: false
        textFormat: TextEdit.RichText
        font: editor.font
        text: "<p>x</p><p>x</p>"
        readonly property rect first: positionToRectangle(0)
        readonly property real step: Math.max(8, positionToRectangle(2).y - first.y)
      }

      Canvas {
        id: paper
        anchors.fill: parent
        visible: root.settings.paper !== "blank"
        property string style: root.settings.paper
        property real step: lineProbe.step
        property real areaTop: flick.y                               // writing area
        property real originY: flick.y + lineProbe.first.y + lineProbe.first.height + 3 - flick.contentY
        property color ink: root.tint(style === "dots" ? 0.16 : 0.07)
        onStyleChanged: requestPaint()
        onStepChanged: requestPaint()
        onOriginYChanged: requestPaint()
        onInkChanged: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
          var ctx = getContext("2d")
          ctx.reset()
          if (style === "blank") return
          var bottom = height - 6
          var y0 = originY - Math.ceil((originY - areaTop) / step) * step     // first rule inside the area
          // Columns line up with the text's left edge and repeat across.
          var x0 = flick.x - Math.floor(flick.x / step) * step
          ctx.fillStyle = ink
          if (style === "dots") {
            for (var y = y0; y < bottom; y += step)
              for (var x = x0; x < width; x += step) ctx.fillRect(Math.round(x) - 0.75, Math.round(y) - 0.75, 1.5, 1.5)
            return
          }
          for (var ly = y0; ly < bottom; ly += step) ctx.fillRect(0, Math.round(ly), width, 1)
          if (style === "grid")
            for (var gx = x0; gx < width; gx += step) ctx.fillRect(Math.round(gx), areaTop, 1, bottom - areaTop)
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
        TapHandler { acceptedButtons: Qt.MiddleButton; onTapped: { root.modal = ""; root.settingsOpen = !root.settingsOpen } }
        // The format bar stays until the notch is right-clicked again.
        TapHandler { acceptedButtons: Qt.RightButton; onTapped: root.setSetting("toolbar", !root.settings.toolbar) }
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
          width: Math.min(contentWidth, topBar.width - 28 - topBar.spacing)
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
              color: tab.confirming ? Color.urgent : (tab.isCurrent ? Color.foreground : Color.muted)
              font.family: root.fontFamily
              font.pixelSize: 12
            }
            Text {
              id: closeGlyph
              anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
              textFormat: Text.PlainText
              text: "×"
              color: tab.confirming ? Color.urgent : Color.muted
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
                editor.forceActiveFocus()
              }
            }
          }
        }

        IconButton {
          glyph: "+"
          onClicked: { root.newTab(); editor.forceActiveFocus() }
        }
      }

      // ---- Editor ----
      Flickable {
        id: flick
        anchors { top: topBar.bottom; left: parent.left; right: parent.right; bottom: formatBar.visible ? formatBar.top : parent.bottom
                  leftMargin: root.pad; rightMargin: root.pad; topMargin: 14; bottomMargin: formatBar.visible ? 10 : root.pad }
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
            editor.forceActiveFocus(); editor.cursorPosition = editor.length; m.accepted = false
          }
        }

        TextEdit {
          id: editor
          width: flick.width
          wrapMode: TextEdit.Wrap
          textFormat: TextEdit.RichText
          baseUrl: "file://" + root.notesDir + "/"
          color: Color.foreground
          selectionColor: Color.accent
          selectedTextColor: Color.background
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
              if (link) Qt.openUrlExternally(link)
            }
          }
          HoverHandler { cursorShape: editor.hoveredLink ? Qt.PointingHandCursor : Qt.IBeamCursor }

          Keys.onPressed: function(event) {
            var ctrl = event.modifiers & Qt.ControlModifier
            var shift = event.modifiers & Qt.ShiftModifier
            if (event.key === Qt.Key_Escape) {
              if (root.modal !== "") root.modal = ""
              else if (root.settingsOpen) root.settingsOpen = false
              else if (root.confirmCloseIndex >= 0) root.confirmCloseIndex = -1
              else root.dismiss()
            } else if (ctrl && shift && event.key === Qt.Key_T) root.reopenTab()
            else if (ctrl && event.key === Qt.Key_T) root.newTab()
            else if (ctrl && event.key === Qt.Key_W) root.closeTab(root.current)
            else if (ctrl && event.key === Qt.Key_S) root.save()
            else if (ctrl && event.key === Qt.Key_B) root.toggleFont("bold")
            else if (ctrl && event.key === Qt.Key_I) root.toggleFont("italic")
            else if (ctrl && event.key === Qt.Key_O) root.showNotes()
            else if (event.key === Qt.Key_F1) { root.settingsOpen = false; root.modal = root.modal === "guide" ? "" : "guide" }
            else if (ctrl && event.key === Qt.Key_Comma) { root.modal = ""; root.settingsOpen = !root.settingsOpen }
            else if (ctrl && (event.key === Qt.Key_Equal || event.key === Qt.Key_Plus)) root.setFontSize(root.settings.fontSize + 1)
            else if (ctrl && event.key === Qt.Key_Minus) root.setFontSize(root.settings.fontSize - 1)
            else if (ctrl && event.key === Qt.Key_0) root.setSetting("fontSize", root.defaults.fontSize)
            else if (ctrl && (event.key === Qt.Key_Tab || event.key === Qt.Key_PageDown))
              root.selectTab((root.current + 1) % root.tabs.length)
            else if (ctrl && (event.key === Qt.Key_Backtab || event.key === Qt.Key_PageUp))
              root.selectTab((root.current - 1 + root.tabs.length) % root.tabs.length)
            else if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_9)
              root.selectTab(Math.min(event.key - Qt.Key_1, root.tabs.length - 1))
            else return
            event.accepted = true
          }
        }
      }

      // Only shown when something is wrong.
      Text {
        visible: root.saveError !== ""
        anchors { left: parent.left; right: parent.right; bottom: formatBar.visible ? formatBar.top : parent.bottom; leftMargin: root.pad; rightMargin: root.pad; bottomMargin: 6 }
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: root.saveError
        color: Color.urgent
        font.family: root.fontFamily
        font.pixelSize: 11
      }

      // ---- Format bar: a centred pill at the bottom; right-click the notch to show or hide ----
      Rectangle {
        id: formatBar
        visible: root.settings.toolbar
        readonly property real avail: card.width - 2 * root.pad
        anchors { bottom: parent.bottom; bottomMargin: 12; horizontalCenter: parent.horizontalCenter }
        width: formatRow.width + 12
        height: formatRow.height + 8
        radius: Math.min(10, root.radius)
        color: root.tint(0.05)
        border.width: 1
        border.color: root.tint(0.07)

        // Wraps onto a second line inside the pill when the window is narrow.
        Flow {
          id: formatRow
          readonly property real fullWidth: {
            var w = 0
            for (var i = 0; i < children.length; i++) w += children[i].width
            return w + spacing * Math.max(0, children.length - 1)
          }
          anchors.centerIn: parent
          width: Math.min(fullWidth, formatBar.avail - 12)
          spacing: 2

            FmtButton { glyph: "󰕌"; enabled: editor.canUndo; onClicked: { editor.undo(); root.markEdited() } }
            FmtButton { glyph: "󰑎"; enabled: editor.canRedo; onClicked: { editor.redo(); root.markEdited() } }
            FmtSeparator {}
            FmtButton { glyph: "B"; bold: true; active: editor.cursorSelection.font.bold; onClicked: root.toggleFont("bold") }
            FmtButton { glyph: "I"; italic: true; active: editor.cursorSelection.font.italic; onClicked: root.toggleFont("italic") }
            FmtButton { glyph: "S"; strike: true; active: editor.cursorSelection.font.strikeout; onClicked: root.toggleFont("strikeout") }
            FmtButton { glyph: "󰇾"; onClicked: root.clearFormatting() }
            FmtSeparator {}
            FmtButton { glyph: ""; enabled: editor.selectedText !== ""; onClicked: { editor.cut(); root.markEdited() } }
            FmtButton { glyph: ""; enabled: editor.selectedText !== ""; onClicked: editor.copy() }
            FmtButton { glyph: ""; enabled: editor.canPaste; onClicked: { editor.paste(); root.markEdited() } }
            FmtSeparator {}
            FmtButton { glyph: ""; onClicked: root.pickImage() }
            FmtSeparator {}
            FmtButton { glyph: "−"; onClicked: root.setFontSize(root.settings.fontSize - 1) }
            Text {
              width: 34; height: 28
              horizontalAlignment: Text.AlignHCenter
              verticalAlignment: Text.AlignVCenter
              textFormat: Text.PlainText
              text: root.settings.fontSize
              color: Color.accent
              font.family: root.fontFamily
              font.pixelSize: 12
            }
            FmtButton { glyph: "+"; onClicked: root.setFontSize(root.settings.fontSize + 1) }
        }
      }

      // ---- Modal: notes list or guide ----
      Item {
        anchors.fill: parent
        visible: root.modal !== ""

        Rectangle {
          anchors.fill: parent
          color: Qt.rgba(Color.background.r, Color.background.g, Color.background.b, 0.45)
          MouseArea { anchors.fill: parent; onClicked: { root.modal = ""; editor.forceActiveFocus() } }
        }

        Rectangle {
          id: modalPanel
          anchors.centerIn: parent
          width: Math.min(440, parent.width - 2 * root.pad)
          height: Math.min(modalBody.implicitHeight + 36, parent.height - 2 * root.pad)
          radius: Math.min(10, root.radius)
          color: Qt.rgba(Color.background.r, Color.background.g, Color.background.b, 0.96)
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
              text: root.modal === "guide" ? strings.t("guide") : strings.t("notes")
              color: Color.foreground
              font.family: root.fontFamily
              font.pixelSize: 14
              font.bold: true
            }

            ListView {
              id: notesView
              visible: root.modal === "notes"
              width: parent.width
              height: visible ? Math.max(30, Math.min(contentHeight, modalPanel.parent.height - 2 * root.pad - 36 - 30)) : 0
              clip: true
              spacing: 2
              boundsBehavior: Flickable.StopAtBounds
              model: root.noteEntries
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
                  color: modelData.trashed ? Color.muted : Color.foreground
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
                      color: Color.foreground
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

      // ---- Settings popover: right-click the notch (or Ctrl+,) ----
      Rectangle {
        visible: root.settingsOpen
        anchors { top: notch.bottom; horizontalCenter: parent.horizontalCenter; topMargin: 4 }
        width: 280
        height: settingsColumn.implicitHeight + 24
        radius: Math.min(8, root.radius)
        color: Qt.rgba(Color.background.r, Color.background.g, Color.background.b, 0.94)
        border.width: 1
        border.color: root.tint(0.12)

        Column {
          id: settingsColumn
          anchors { fill: parent; margins: 12 }
          spacing: 6

          SettingRow {
            label: strings.t("fontSize")
            value: root.settings.fontSize + "px"
            onDecrease: root.setSetting("fontSize", Math.max(10, root.settings.fontSize - 1))
            onIncrease: root.setSetting("fontSize", Math.min(40, root.settings.fontSize + 1))
          }
          SettingRow {
            label: strings.t("opacity")
            value: Math.round(root.settings.opacity * 100) + "%"
            onDecrease: root.setSetting("opacity", Math.max(0.1, Math.round(root.settings.opacity * 20 - 1) / 20))
            onIncrease: root.setSetting("opacity", Math.min(1, Math.round(root.settings.opacity * 20 + 1) / 20))
          }
          SettingRow {
            label: strings.t("corners")
            value: root.radius + "px"
            onDecrease: root.setSetting("radius", Math.max(0, root.radius - 2))
            onIncrease: root.setSetting("radius", Math.min(40, root.radius + 2))
          }
          SettingRow {
            label: strings.t("paper")
            value: strings.t("paper." + root.settings.paper)
            readonly property int at: root.papers.indexOf(root.settings.paper)
            onDecrease: root.setSetting("paper", root.papers[(at + root.papers.length - 1) % root.papers.length])
            onIncrease: root.setSetting("paper", root.papers[(at + 1) % root.papers.length])
          }

          Rectangle { width: parent.width; height: 1; color: root.tint(0.08) }

          LinkRow { label: strings.t("notes"); onClicked: root.showNotes() }
          LinkRow { label: strings.t("openFolder"); onClicked: Quickshell.execDetached(["xdg-open", root.notesDir]) }
          LinkRow {
            label: strings.t("resetWindow")
            onClicked: root.resetGeometry()
          }

          LinkRow { label: strings.t("guide"); onClicked: { root.settingsOpen = false; root.modal = "guide" } }
        }
      }
    }
  }

  // ---- Small components ----
  component IconButton: Rectangle {
    id: btn
    property string glyph
    property bool active: false
    signal clicked()
    width: 28; height: 28
    radius: Math.min(6, root.radius)
    color: active || btnMouse.containsMouse ? root.tint(0.08) : "transparent"
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: btn.glyph
      color: btn.active ? Color.accent : Color.muted
      font.family: root.fontFamily
      font.pixelSize: 14
    }
    MouseArea { id: btnMouse; anchors.fill: parent; hoverEnabled: true; onClicked: btn.clicked() }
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
      color: Color.foreground
      font.family: root.fontFamily
      font.pixelSize: 12
    }
    Row {
      anchors { right: parent.right; verticalCenter: parent.verticalCenter }
      spacing: 2
      IconButton { glyph: "‹"; onClicked: row.decrease() }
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
      IconButton { glyph: "›"; onClicked: row.increase() }
    }
  }

  component FmtButton: Rectangle {
    id: tb
    property string glyph
    property bool active: false
    property bool bold: false
    property bool italic: false
    property bool strike: false
    signal clicked()
    width: 28; height: 28
    radius: Math.min(6, root.radius)
    opacity: enabled ? 1 : 0.35
    color: active ? root.tint(0.12) : (tbMouse.containsMouse ? root.tint(0.07) : "transparent")
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: tb.glyph
      color: tb.active ? Color.accent : Color.foreground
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
      onClicked: { if (tb.enabled) tb.clicked(); editor.forceActiveFocus() }
    }
  }

  component FmtSeparator: Item { width: 9; height: 28; Rectangle { anchors.centerIn: parent; width: 1; height: 16; color: root.tint(0.12) } }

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

  component LinkRow: Rectangle {
    id: link
    property string label
    signal clicked()
    width: parent ? parent.width : 0
    height: 26
    radius: Math.min(6, root.radius)
    color: linkMouse.containsMouse ? root.tint(0.06) : "transparent"
    Text {
      anchors { left: parent.left; leftMargin: 6; verticalCenter: parent.verticalCenter }
      textFormat: Text.PlainText
      text: link.label
      color: linkMouse.containsMouse ? Color.accent : Color.foreground
      font.family: root.fontFamily
      font.pixelSize: 12
    }
    MouseArea { id: linkMouse; anchors.fill: parent; hoverEnabled: true; onClicked: link.clicked() }
  }
}
