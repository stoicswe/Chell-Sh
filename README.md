# Chell-Sh

A minimalist, fast terminal for macOS, written in Swift, with Liquid Glass throughout.

## Features

- **Own terminal engine**: an xterm-compatible VT parser and screen model. It handles 256-color and truecolor, curly/dotted/dashed/double underlines with their own colors, OSC 8 hyperlinks, the alternate screen, scroll regions, mouse reporting (SGR), bracketed paste, focus events, synchronized output (mode 2026), DEC line drawing, wide characters and emoji, and re-wrapping text when the window is resized.
- **In-terminal graphics**: Kitty graphics protocol, iTerm2 inline images (`imgcat`) and Sixel.
- **Rendering**: CoreText with a per-line render cache. Box-drawing, block and Powerline glyphs are drawn as shapes so they join without gaps.
- **Liquid Glass**: a frosted glass window background, a glass block cursor that glides between cells, and a glass tab strip.
- **Tabs**: `⌘N` opens a new tab, `⇧⌘N` a new window, `⌘W` closes, `⌘1`–`⌘9` select, `⇧⌘[` / `⇧⌘]` switch. New tabs open in the current tab's folder.
- **Apple Intelligence tab organization** (on by default): the on-device model names tabs and groups related ones into tinted clusters. Without Apple Intelligence, tabs are grouped by git repository or project folder.
- **Automatic Secure Keyboard Entry**: turned on only while a program is asking for a password (echo off in canonical mode, as with `sudo`, `ssh` and `passwd`), and off right after.
- **zsh integration**: your own `.zshenv`/`.zprofile`/`.zshrc` load as usual. Chell adds:
  - prompt marks, with green or red status markers and `⌘↑` / `⌘↓` to jump between prompts
  - working-directory and title reporting
  - completion and history defaults when you haven't configured them
  - **syntax highlighting as you type** and **history suggestions** (`→` accepts). If you already use zsh-syntax-highlighting or zsh-autosuggestions, Chell leaves those features to them.
- Light and dark themes (follow the system or pick one), `⌘+` / `⌘-` font size, drag-and-drop paths, `⌘`-click links.

## Build

Requires macOS 26+ and Xcode 26+.

```bash
scripts/build-app.sh          # builds build/Chell.app (release)
open build/Chell.app
swift test                    # emulator unit tests
```

If `xcode-select` points at the Command Line Tools, the script uses `/Applications/Xcode.app` automatically.

## Distribution

See [docs/APP_STORE.md](docs/APP_STORE.md).
