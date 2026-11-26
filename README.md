# Omanotes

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
  Scroll or middle-drag to move around, Ctrl+scroll or pinch to zoom. Ctrl+V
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
  list (Ctrl+O) can bring them back.
- **Moves and resizes like any floating window.** Drag the notch at the top
  to move it, or drag any edge to resize. It reopens where you left it.
- **Quiet save indicator.** The notch turns the accent colour when
  everything is on disk.

## Install

```sh
omarchy plugin add https://github.com/Carlthegreatt/omanotes --enable
```

It uses `wl-paste` (wl-clipboard) and `magick` (ImageMagick) for pictures;
Omarchy ships both. Then add the key and the window rule to your Hyprland config.

`~/.config/hypr/bindings.lua`:

```lua
-- Omanotes. SUPER+Z is free by default.
o.bind("SUPER + Z", "Notes", "omarchy-shell shell toggle carl.notes '{}'")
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
| Ctrl+O               | All notes, including closed ones          |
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

Settings: font size, background opacity, corner rounding, theme (Omarchy,
dark or light), dot grid, new note,
new canvas, open the notes folder, reset the window, notes list and guide.

You can also open a menu directly, for example to bind the notes list to a
key:

```sh
omarchy-shell shell summon carl.notes '{"modal":"notes"}'
omarchy-shell shell summon carl.notes '{"modal":"guide"}'
omarchy-shell shell summon carl.notes '{"modal":"format"}'   # show the format bar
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
- After a save, a literal `*word*` typed as text reads back as italic.
- The eraser removes whole strokes. Zoom and position aren't saved: a canvas
  reopens at 100% after a shell restart.
- Closed notes stay in `.trash`, and pictures stay in `images/` after the
  note or canvas using them is gone, until you clean them up yourself.
- Pasted pictures can be PNG, JPEG, GIF, WebP or BMP; an animated one keeps
  its first frame.
- Typing in the third of a second before a shutdown or shell restart may not
  be saved.
- Pinning keeps the window above tiled windows; another floating window you
  click can still come in front of it.

## License

MIT
