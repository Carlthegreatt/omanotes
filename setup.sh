#!/bin/sh
# Omanotes setup (optional): adds the Super+Z key to your Hyprland config, then
# reloads it. The window needs no rule; the plugin sets that up itself. Running
# it again skips a key already there. Each file it changes is backed up first as
# <file>.bak.<time>, the way Omarchy's own tools do.
set -eu

hypr="$HOME/.config/hypr"
stamp=$(date +%s)

# add <file> <text already there?> <lines to append>
add() {
  file="$hypr/$1"
  if [ ! -f "$file" ]; then
    printf '%s not found. Add this to your Hyprland config yourself:\n\n%s\n\n' "$file" "$3"
    return
  fi
  if grep -qF -- "$2" "$file"; then
    echo "$1: already set up"
    return
  fi
  cp -- "$file" "$file.bak.$stamp"
  printf '\n%s\n' "$3" >> "$file"
  echo "$1: added (backup: $1.bak.$stamp)"
}

# Super+Z is free in Omarchy, but another binding may have taken it since.
# Lua bindings show only their description, so the config file decides first.
taken=""
if ! grep -qF io.github.carlthegreatt.omanotes "$hypr/bindings.lua" 2>/dev/null; then
  taken=$(hyprctl binds -j 2>/dev/null | jq -r '.[] | select(.modmask == 64 and (.key | ascii_downcase) == "z") | (.description // .arg)' 2>/dev/null || true)
fi
if [ -n "$taken" ]; then
  echo "Super+Z is already bound (to \"$taken\")."
  echo "Skipping the key. Bind another one to: omarchy-shell shell toggle io.github.carlthegreatt.omanotes '{}'"
else
  add bindings.lua "io.github.carlthegreatt.omanotes" '-- Omanotes. SUPER+Z is free by default.
o.bind("SUPER + Z", "Notes", "omarchy-shell shell toggle io.github.carlthegreatt.omanotes '"'"'{}'"'"'")'
fi

if command -v hyprctl >/dev/null 2>&1; then
  hyprctl reload >/dev/null
  errors=$(hyprctl configerrors)
  if [ -n "$errors" ] && [ "$errors" != "no errors" ]; then
    echo "Hyprland reports config errors:"
    echo "$errors"
    exit 1
  fi
fi
echo "Done. Press Super+Z."
