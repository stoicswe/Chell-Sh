# Chell-Sh

A minimalist, fast terminal for macOS, written in Swift, with Liquid Glass throughout.

## Features

- **Own terminal engine**: an xterm-compatible VT parser and screen model. It handles 256-color and truecolor, curly/dotted/dashed/double underlines with their own colors, OSC 8 hyperlinks, the alternate screen, scroll regions, mouse reporting (SGR), bracketed paste, focus events, synchronized output (mode 2026), DEC line drawing, wide characters and emoji, and re-wrapping text when the window is resized.
- **In-terminal graphics**: Kitty graphics protocol, iTerm2 inline images (`imgcat`) and Sixel.
- **Rendering**: CoreText with a per-line render cache. Box-drawing, block and Powerline glyphs are drawn as shapes so they join without gaps.
- **Liquid Glass**: a frosted glass window background, a glass block cursor that glides between cells, and a glass tab strip.
- **Tabs**: `⌘N` opens a new tab, `⇧⌘N` a new window, `⌘W` closes, `⌘1`–`⌘9` select, `⇧⌘[` / `⇧⌘]` switch. New tabs open in the current tab's folder.
- **Apple Intelligence tab organization** (on by default): the on-device model names tabs and groups related ones into tinted clusters. Names combine the tab's path with the last command that succeeded (failed commands, and ones like `ls` and `cd`, don't count). Without Apple Intelligence, tabs get names like `git push · Website` and are grouped by git repository or project folder.
- **Automatic Secure Keyboard Entry**: turned on only while a program is asking for a password (echo off in canonical mode, as with `sudo`, `ssh` and `passwd`), and off right after.
- **zsh integration**: your own `.zshenv`/`.zprofile`/`.zshrc` load as usual. Chell adds:
  - prompt marks, with green or red status markers and `⌘↑` / `⌘↓` to jump between prompts
  - working-directory and title reporting
  - completion and history defaults when you haven't configured them
  - **syntax highlighting as you type** and **history suggestions** (`→` accepts). If you already use zsh-syntax-highlighting or zsh-autosuggestions, Chell leaves those features to them.
- **Vertical tabs** (`⌃⌘S`, or in Settings): a glass sidebar with AI groups as collapsible sections. Each row shows the tab's folder or running command.
- **Session restore**: windows, tabs, names, groups, recent commands and scrollback (with colors) come back after quitting, updating or restarting the Mac. Each tab starts a fresh shell in its old folder. Shutting down is never held up by a "processes are running" prompt.
- **Updates**: Chell checks this repo's GitHub releases daily (or via **Chell → Check for Updates…**). It can download the new version, verify it against its published SHA-256 checksum and code signature, and relaunch into it.
- Light and dark themes (follow the system or pick one), `⌘+` / `⌘-` font size, drag-and-drop paths, `⌘`-click links.

## Build

Requires macOS 26+ and Xcode 26+.

```bash
scripts/build-app.sh          # builds build/Chell.app (release)
open build/Chell.app
swift test                    # emulator unit tests
```

If `xcode-select` points at the Command Line Tools, the script uses `/Applications/Xcode.app` automatically.

## Releases

Every push to `main` runs [.github/workflows/release.yml](.github/workflows/release.yml), which tests, builds and publishes a GitHub release. The version comes from the build's UTC date and time:

- app version `2026.12.21`, build number `20261221143005`
- tag `v2026.12.21-143005`
- download `Chell-v2026.12.21-143005.zip` (with a `.sha256` checksum)

It can also be started by hand from the Actions tab. Builds are ad-hoc signed until a Developer ID certificate is added.

## Distribution

See [docs/APP_STORE.md](docs/APP_STORE.md).
