# Installing FreeNotch

Requirements: macOS 14 Sonoma or later, on Apple Silicon or Intel.

## Option 1: download the app

1. Go to the [latest release](https://github.com/fraaancesco/FreeNotch/releases/latest) and download
   `FreeNotch-<version>.dmg` (or the `.zip`).
2. Open the DMG and drag **FreeNotch** onto **Applications**.
3. Open FreeNotch from Applications. Because the app is not notarized by Apple, macOS blocks the first launch
   with a message like *"FreeNotch" can't be opened* or *Apple could not verify…*. Allow it in one of two ways:

   **From System Settings**
   1. Click **Done** (not *Move to Trash*).
   2. Open **System Settings → Privacy & Security**, scroll down to the message about FreeNotch
      and click **Open Anyway**, then confirm with your password or Touch ID.

   **From the Terminal**
   ```bash
   xattr -dr com.apple.quarantine /Applications/FreeNotch.app
   open /Applications/FreeNotch.app
   ```

   You only need to do this once.

FreeNotch has no Dock icon. You'll find it in the menu bar (a small rectangle icon) and, of course, in the notch.

## Option 2: build from source

You need Xcode, or just the Command Line Tools (`xcode-select --install`), with Swift 5.9 or later.

```bash
git clone https://github.com/fraaancesco/FreeNotch.git
cd FreeNotch
./build.sh --install
```

`build.sh` options:

| Command | Result |
|---|---|
| `./build.sh` | builds `build/FreeNotch.app` |
| `./build.sh --install` | builds, copies to `/Applications` and launches |
| `./build.sh --dmg` | builds `build/FreeNotch-<version>.dmg` and `.zip` for distribution |

An app you build yourself is not quarantined, so it opens without the Gatekeeper step.

## First launch

- **Launch at login**: menu bar icon → **Open at login**.
- **Music and Spotify**: the first time a player is running, macOS asks whether FreeNotch may control it. Click **OK**.
  If you denied it, turn it back on in **System Settings → Privacy & Security → Automation → FreeNotch**.
- **Claude usage** (Agents tab): sign in to [Claude Code](https://docs.anthropic.com/en/docs/claude-code) in a terminal.
  FreeNotch reads that sign-in from the Keychain; macOS may ask once for permission, click **Always Allow**.
- **Codex usage** (Agents tab): install Codex and run `codex login`.

## Updating

Download the new release and replace the app in Applications, or from source:

```bash
cd FreeNotch && git pull && ./build.sh --install
```

## Uninstalling

1. Menu bar icon → turn off **Open at login**, then **Quit FreeNotch**.
2. Delete the app and its preferences:

```bash
rm -rf /Applications/FreeNotch.app
defaults delete dev.fraaancois.FreeNotch
```

## Troubleshooting

| Problem | Fix |
|---|---|
| The panel doesn't open on hover | Make sure FreeNotch is running (menu bar icon). With an external display as main, the panel sits on the built-in screen with the notch |
| Nothing shows in now playing | Only Music and Spotify are supported. Check **Privacy & Security → Automation** |
| Agents says "Not connected" | Sign in to Claude Code / run `codex login`, then press refresh in the card |
| Temperatures show "–" | Sensors are read on Apple Silicon only |
