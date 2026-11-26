# Omanotes

![Omanotes: a note on the left, a canvas on the right](preview.png)

A minimal, glassy scratch pad for [Omarchy](https://omarchy.org). Press
**Super+Z** and a plain, see-through window fades in, with tabs at the top and
a dot grid behind your text. It follows your Omarchy theme, floats above your
other windows on every workspace, and leaves the apps behind it clickable.

- **Paste screenshots.** Ctrl+V with an image on the clipboard saves it to
  `Notes/images` and puts it in the note; text pastes as usual. Put the
  cursor beside an image and Ctrl+= / Ctrl+− (or the bar's − / +) resize it;
  the width is saved as `![image|300](…)`, which Obsidian also reads.
- **Formatting without clutter.** Middle-click the notch for a format bar:
  undo, redo, bold, italic, strikethrough, clear, cut, copy, paste, insert
  image and text size, docked at the bottom. It stays until you middle-click
  the notch again.
- **Canvas tabs.** Ctrl+D turns an empty tab into a canvas for drawing (or
  back into a note), and right-clicking + opens a new note or canvas. The
  format bar then holds pen, eraser, a hand tool, a colour palette (ink and
  accent follow the theme, plus six fixed colours), pen size, zoom and clear.
  Scroll or middle-drag to move around, Ctrl+scroll or pinch to zoom; each
  canvas reopens where you left it. A drawing tablet's pen pressure sets the
  line width. Ctrl+V
  (or the picture button) puts a picture on a canvas; with the hand tool,
  drag it to move, drag its corner to resize, and Delete removes it. Each
  canvas is saved as an `.svg` you can open anywhere, pictures included.
- **Omarchy, dark or light.** Follows your Omarchy theme by default; Settings
  can switch it to a fixed dark or light look.
- **Saved as you type.** Each note is a Markdown file in
  `~/Documents/Notes/Scratchpad/Notes`, named after its first line (kept
  short) and written a third of a second after you stop typing. Every save goes to disk in one
  step, so a crash never leaves a half-written note.
- **Nothing is lost by accident.** A tab with text needs two presses to
  close, and closed notes go to `.trash` in the same folder, where the notes
  list (Ctrl+O) can bring them back. The list has a search box that matches
  names and note text. Settings › Clean up deletes closed tabs older than 30
  days and pictures nothing uses any more, after asking once.
- **Moves and resizes like any floating window.** Drag the notch at the top
  to move it, or drag any edge to resize. It reopens where you left it.
- **A short tour on first use.** Five pages on tabs, the notch, pictures and
  canvases; Settings › Welcome tour shows it again.
- **Quiet save indicator.** The notch turns the accent colour when
  everything is on disk.

## Install

```sh
omarchy plugin add https://github.com/Carlthegreatt/omanotes --enable
sh ~/.config/omarchy/plugins/io.github.carlthegreatt.omanotes/setup.sh
```

`setup.sh` adds the Super+Z key and the window rule below to your Hyprland
config (backing up each file it changes as `<file>.bak.<time>`), skips anything
already there, and leaves the key alone if Super+Z is taken. To do it by hand
instead:

`~/.config/hypr/bindings.lua`:

```lua
-- Omanotes. SUPER+Z is free by default.
o.bind("SUPER + Z", "Notes", "omarchy-shell shell toggle io.github.carlthegreatt.omanotes '{}'")
```

`~/.config/hypr/looknfeel.lua` (or any file your `hyprland.lua` loads):

```lua
-- Omanotes: a floating window pinned to every workspace. The plugin sets its
-- position and rounding itself just before each opening.
o.window({ title = "^carl-notes$" }, {
  float = true,
  pin = true,
  border_size = 0,
  no_shadow = true,
  animation = "popin 100%", -- never scales, so opening and hiding is a plain fade
})
```

Check the config with `hyprctl reload && hyprctl configerrors`.

It uses `wl-paste` (wl-clipboard) and `magick` (ImageMagick) for pictures;
Omarchy ships both.

## Remove

```sh
omarchy plugin remove io.github.carlthegreatt.omanotes
```

Then delete the two Omanotes blocks from `~/.config/hypr/bindings.lua` and
`~/.config/hypr/looknfeel.lua` (or restore the `.bak.<time>` copies
`setup.sh` made). Your notes stay in `~/Documents/Notes/Scratchpad` until you
delete that folder.

## Use

| Key or action        | What it does                              |
| -------------------- | ----------------------------------------- |
| Super+Z              | Show or hide the notes                    |
| Esc                  | Hide (or close a menu)                    |
| Ctrl+T / Ctrl+W      | New tab / close tab (twice if it has text) |
| Right-click +        | New note or new canvas                    |
| Ctrl+Shift+T         | Reopen the last closed tab                |
| Ctrl+D               | Empty tab: note ⇄ canvas (a tab with content opens a new one) |
| Ctrl+Tab, Ctrl+1–9   | Switch tabs                               |
| Ctrl+O               | All notes, including closed ones; type to search, Enter opens the first |
| Ctrl+= / − / 0       | Text size bigger / smaller / reset (zoom on a canvas) |
| Scroll / middle-drag | Move around a canvas (Ctrl+scroll or pinch zooms) |
| Ctrl+V               | Paste text, or a picture (into a note or onto a canvas) |
| Delete               | Remove the picture picked with the hand tool |
| Ctrl+Z / Ctrl+Shift+Z | Undo / redo                              |
| Ctrl+B / Ctrl+I      | Bold / italic                             |
| Ctrl+click a link    | Open it                                   |
| Ctrl+S               | Save now (it also autosaves)              |
| Ctrl+, or right-click the notch | Settings                       |
| Middle-click the notch | Show or hide the format bar             |
| F1                   | Guide                                     |
| Drag the notch       | Move the window                           |
| Double-click the notch | Re-centre at the default size           |
| Drag an edge         | Resize                                    |

Settings has two tabs. **General**: new note, new canvas, notes list, clean
up, open the notes folder, reset the window, guide and welcome tour.
**Preferences**: the shortcut, font size, background opacity, corner rounding,
theme (Omarchy, dark or light), and switches for:

- Dot grid
- Narrow text column (at most 720px wide, centred)
- Hide when clicking outside (a click anywhere else hides it, like Omarchy's popups)
- Start a new note on open (an empty tab already open is reused)
- Ask before closing a tab (on by default)
- Clean up old files weekly (the Clean up action, run automatically)

**Changing the shortcut:** Settings › Preferences › Shortcut › Change, then
press the new combination (with Super, Ctrl or Alt). It refuses one another
binding already uses, backs up `~/.config/hypr/bindings.lua`, changes only the
Omanotes line, reloads Hyprland, and puts the file back if Hyprland reports a
new config error.

You can also open a menu directly, for example to bind the notes list to a
key:

```sh
omarchy-shell shell summon io.github.carlthegreatt.omanotes '{"modal":"notes"}'
omarchy-shell shell summon io.github.carlthegreatt.omanotes '{"modal":"guide"}'
omarchy-shell shell summon io.github.carlthegreatt.omanotes '{"modal":"welcome"}' # the welcome tour
omarchy-shell shell summon io.github.carlthegreatt.omanotes '{"modal":"preferences"}' # or "settings"
omarchy-shell shell summon io.github.carlthegreatt.omanotes '{"modal":"format"}'   # show the format bar
```

## Files

```
~/Documents/Notes/Scratchpad/
├── Notes/
│   ├── <first line>.md  one file per note tab
│   └── images/          pasted or inserted pictures (wider than 1920px scaled down)
├── Canvases/
│   ├── Canvas.svg       one file per canvas tab ("Canvas 2.svg", …)
│   └── images/          pictures on canvases
├── .scratchpad.json     tab order, window position and size, settings
└── .trash/              closed tabs, as "<title> ~<date>.md" (or .svg)
```

If `.scratchpad.json` is lost, every note and canvas still opens as a tab. If
it's damaged, a copy is kept as `.scratchpad.json.corrupt-<time>` and it's
rebuilt. Files from older versions, kept loose in the folder, are moved into
`Notes/` and `Canvases/` on start (never over a file with the same name).

## Limits

- Notes are Markdown, so text colours and fonts per word aren't available;
  bold, italic, strikethrough, links and images are.
- The eraser removes whole strokes. Pen pressure shows in this app; other
  viewers draw a pressure stroke at one width.
- Pictures in a note load only from its `images/` folder: a picture linked
  from the web or elsewhere on disk isn't shown, and Ctrl+click opens only
  web and mail links.
- Undo can't bring back a picture that Clean up has already deleted.
- Pasted pictures can be PNG, JPEG, GIF, WebP or BMP; an animated one keeps
  its first frame.
- Typing in the third of a second before a shutdown or shell restart may not
  be saved.
- Pinning keeps the window above tiled windows; another floating window you
  click can still come in front of it.

## License

MIT
