#!/bin/sh
# Omanotes: change the key that shows or hides the notes.
# Usage: shortcut.sh <bindings.lua> <plugin id> <combo> <modmask> <key>
#   combo   as written in bindings.lua, e.g. "SUPER + SHIFT + N"
#   modmask Hyprland's modifier mask (SHIFT 1, CTRL 4, ALT 8, SUPER 64)
#   key     Hyprland's key name, e.g. N, F9, SPACE
# Exit: 0 saved (prints the backup path), 2 Hyprland reported a new config
# error and the file was put back (prints it), 3 the combination is taken
# (prints by what), 4 no bindings file, 5 couldn't back it up.
# The combination comes from a fixed set of names in Notes.qml, never from text.

f="$1"; id="$2"; combo="$3"; mask="$4"; key="$5"
[ -f "$f" ] || exit 4

# Taken by another binding? Ours is the one described as "Notes".
other=$(hyprctl binds -j | jq -r --argjson m "$mask" --arg k "$key" '
  .[] | select(.modmask == $m and (.key | ascii_downcase) == ($k | ascii_downcase))
      | if (.description // "") != "" then .description else .dispatcher end' | grep -vx Notes | head -1)
if [ -n "$other" ]; then echo "$other"; exit 3; fi

before=$(hyprctl configerrors)
stamp=$(date +%s)
cp -- "$f" "$f.bak.$stamp" || exit 5

if grep -qE "^[[:space:]]*o\.bind\(.*toggle $id" "$f"; then
  sed -i -E "/^[[:space:]]*o\.bind\(.*toggle $id/ s/o\.bind\(\"[^\"]*\"/o.bind(\"$combo\"/" "$f"
else
  printf '\n-- Omanotes\no.bind("%s", "Notes", "omarchy-shell shell toggle %s '"'"'{}'"'"'")\n' "$combo" "$id" >> "$f"
fi

hyprctl reload >/dev/null
sleep 0.3
after=$(hyprctl configerrors)
if [ "$after" != "$before" ]; then
  cp -- "$f.bak.$stamp" "$f"
  hyprctl reload >/dev/null
  echo "$after" | head -1
  exit 2
fi
echo "$f.bak.$stamp"
