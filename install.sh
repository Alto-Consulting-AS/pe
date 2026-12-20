#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ "${1:-}" != "--built" ]; then ./build.sh; fi
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
dest="$HOME/Applications/PE.app"
bin="$HOME/.local/bin"
if [ -e "$dest" ]; then
  test "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" = local.dpe.Editor
fi
if [ -e "$bin/pe" ]; then cmp pe "$bin/pe"; fi
codesign --verify --strict build/PE.app
ditto --norsrc --noextattr build/PE.app "$dest"
codesign --verify --strict "$dest"
install -m 755 pe "$bin/pe"
for legacy in de editor dedit; do
  if [ ! -e "$bin/$legacy" ] || sed -E 's#Applications/(Editor|dEdit|DE)\.app#Applications/PE.app#' "$bin/$legacy" | cmp -s - pe; then
    install -m 755 pe "$bin/$legacy"
  fi
done
for old in "$HOME/Applications/DE.app" "$HOME/Applications/dEdit.app" "$HOME/Applications/Editor.app"; do
  if [ -d "$old" ] && [ "$(plutil -extract CFBundleIdentifier raw "$old/Contents/Info.plist")" = local.dpe.Editor ]; then
    mv "$old" "$HOME/.Trash/$(basename "$old" .app)-previous-$(date +%s).app"
  fi
done
