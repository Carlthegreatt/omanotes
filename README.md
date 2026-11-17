# Omanotes

A minimal, glassy scratch pad for [Omarchy](https://omarchy.org). Press
**Super+Z** and a plain, see-through window fades in, with tabs at the top and
a dot grid behind your text. It follows your Omarchy theme, floats above your
other windows on every workspace, and leaves the apps behind it clickable.

- **Formatting without clutter.** Middle-click the notch for a format bar:
  undo, redo, bold, italic, strikethrough, clear, cut, copy, paste, insert
  image and text size, docked at the bottom. It stays until you middle-click
  the notch again.
- **Drawing tabs.** Ctrl+D turns an empty tab into a drawing pad (or back
  into a note). The format bar then holds pen, eraser, ink or accent colour,
  pen size and clear. Strokes are drawn in your current theme's colours and
  saved as an `.svg` you can open anywhere.
- **Saved as you type.** Each tab is a Markdown file in
  `~/Documents/Notes/Scratchpad`, named after its first line (kept short) and written a
  third of a second after you stop typing. Every save goes to disk in one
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

Then add the key and the window rule to your Hyprland config.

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
| Ctrl+Shift+T         | Reopen the last closed tab                |
| Ctrl+D               | Empty tab: note ⇄ drawing (a tab with content opens a new one) |
| Ctrl+Tab, Ctrl+1–9   | Switch tabs                               |
| Ctrl+O               | All notes, including closed ones          |
| Ctrl+= / − / 0       | Text size bigger / smaller / reset        |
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

Settings: font size, background opacity, corner rounding, dot grid, turn the
tab into a drawing or a note, open the notes folder, reset the window, notes list and guide.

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
├── <first line>.md      one file per note tab
├── Drawing.svg          one file per drawing tab ("Drawing 2.svg", …)
├── images/              pictures added with "Insert image" (wide ones scaled to 720px)
├── .scratchpad.json     tab order, window position and size, settings
└── .trash/              closed notes, as "<title> ~<date>.md"
```

If `.scratchpad.json` is lost, every `.md` file in the folder still opens as
a tab. If it's damaged, a copy is kept as `.scratchpad.json.corrupt-<time>` and
it's rebuilt.

## Limits

- Notes are Markdown, so text colours and fonts per word aren't available;
  bold, italic, strikethrough, links and images are.
- After a save, a literal `*word*` typed as text reads back as italic.
- The eraser removes whole strokes, and a drawing doesn't scroll: it's the
  size of the window.
- Closed notes stay in `.trash` until you empty it yourself.
- Typing in the third of a second before a shutdown or shell restart may not
  be saved.
- Pinning keeps the window above tiled windows; another floating window you
  click can still come in front of it.

## License

MIT
