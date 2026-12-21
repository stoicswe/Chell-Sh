# Shipping Chell: Mac App Store vs. direct download

## The blocker: App Sandbox

Every Mac App Store app must enable the App Sandbox (`com.apple.security.app-sandbox`).
The sandbox is inherited by child processes, so the zsh that Chell starts, and every
command typed into it, would run inside Chell's sandbox:

- **Files:** only Chell's container is reachable. Your home folder, `~/.zshrc`, project
  folders and `/opt/homebrew` are not, unless you pick them in an Open panel (security-scoped
  bookmarks can keep that access across launches).
- **Tools:** `git`, `brew`, compilers and `ssh` keys either fail or see an empty home. Child
  processes cannot get more rights than the app.
- **Exceptions:** temporary-exception entitlements (for example a read-write exception for
  `/`) are routinely rejected for terminals, and a non-sandboxed helper cannot ship through
  the store.

This is why iTerm2, Ghostty, Warp, Kitty and Alacritty all ship outside the store. The
terminal-like apps in the store are SSH clients, or sandboxed shells with their own built-in
command set.

The rest of Chell is store-compatible: Liquid Glass, FoundationModels, `forkpty`, and
`EnableSecureEventInput` all work under the sandbox.

## Options

| | Direct download (Developer ID) | Mac App Store |
|---|---|---|
| Full zsh with your config and tools | Yes | No (sandboxed) |
| Needs Apple Developer Program ($99/yr) | Yes | Yes |
| Review | Notarization only (automated, minutes) | App Review |
| Updates | Sparkle, or a Homebrew cask | Store |
| Discoverability | Website, Homebrew | Store search |

**Recommended:** ship a notarized Developer ID build (DMG and Homebrew cask, with Sparkle
for updates). Consider a store edition later only as a deliberately different product. One
option: a sandboxed "Chell Lite" that opens SSH sessions, including `ssh localhost` when
Remote Login is on, so the shell runs outside the sandbox. That keeps the UI, glass and AI
tab features, but adds setup friction and needs App Review sign-off.

## Steps for the Developer ID build

1. Join the Apple Developer Program and create a "Developer ID Application" certificate.
2. Build and sign with the hardened runtime (already set in `scripts/build-app.sh`):
   `CODESIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" scripts/build-app.sh`
3. Package (`hdiutil create -volname Chell -srcfolder build/Chell.app -ov Chell.dmg`) and sign the DMG.
4. Notarize: `xcrun notarytool submit Chell.dmg --keychain-profile <profile> --wait`
5. Staple: `xcrun stapler staple Chell.dmg`
6. Optional: publish a Homebrew cask and add Sparkle for updates.
