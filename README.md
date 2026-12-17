# FreeNotch

A free, open-source notch hub for macOS. Hover over the MacBook notch and it opens into a panel with
your music, a file shelf, Claude Code and Codex usage, a control panel, a Pomodoro timer and clipboard history.

It's an alternative to NotchNook, written in Swift and SwiftUI, with no account, no tracking and no subscription.

![FreeNotch Home tab](docs/screenshots/home.png)

> macOS 14 Sonoma or later · Apple Silicon and Intel · works on Macs without a notch too (virtual notch)

## Install

**Quick install:** download `FreeNotch-<version>.dmg` from the
[latest release](https://github.com/fraaancesco/FreeNotch/releases/latest), open it and drag FreeNotch to Applications.

The app is not notarized by Apple, so the first launch needs one extra step. The full guide, with building from
source and uninstalling, is in [INSTALL.md](INSTALL.md).

```bash
# Or build it yourself (needs Xcode or the Command Line Tools)
git clone https://github.com/fraaancesco/FreeNotch.git
cd FreeNotch
./build.sh --install
```

## Features

The panel has four tabs.

### Home

![Home: now playing and control panel](docs/screenshots/home.png)

- **Now playing** for Music and Spotify: artwork, title, progress, play/pause, previous and next.
- **Control panel**: buttons that open the terminal (iTerm, or Terminal), Activity Monitor, Finder and System Settings,
  plus htop-style meters for CPU, GPU, RAM, SSD space and battery, with chip, SSD and battery temperatures.

### Shelf

![Shelf: files dropped on the notch](docs/screenshots/shelf.png)

- Drag files onto the notch to keep them at hand; the panel opens straight on the shelf.
- Drag them back out, double-click to open, right-click to show in Finder. The shelf keeps references, not copies,
  and survives restarts.

### Agents

![Agents: Claude and Codex usage and estimated cost](docs/screenshots/agents.png)

- **Usage limits** for Claude Code and Codex: 5-hour session and weekly windows, with reset countdowns.
- **Estimated cost** for the last 30 days, per day and per model, computed from your local transcripts at API prices.
  On a subscription plan this is not what you pay; it shows what the same usage would cost on the API.

### Tools

| Timer | Clipboard |
|---|---|
| ![Pomodoro timer](docs/screenshots/tools-timer.png) | ![Clipboard history](docs/screenshots/tools-clipboard.png) |

- **Timer**: Pomodoro (25/5/15 with a cycle of four and a daily count), countdown with presets, and stopwatch.
  A running timer shows up next to the closed notch.
- **Clipboard**: the last 20 texts you copied. Click to copy again, pin the ones you reuse, search.
- **Notes** and **To-do**.

### Closed notch

![Closed notch with music playing](docs/screenshots/closed.png)

While music plays, the artwork and small equalizer bars sit next to the notch; while a timer runs, the countdown does.

## Permissions and privacy

FreeNotch asks for permissions only when a feature needs them:

| What | Why |
|---|---|
| Automation → Music, Spotify | Read the current track and send play/pause/next |
| Keychain (`Claude Code-credentials`) | Read your Claude Code sign-in to fetch usage limits. macOS may ask once |

What leaves your Mac:
- Your Claude token goes only to `api.anthropic.com`, your Codex token only to `chatgpt.com`, and only when you open the Agents tab.
- Model prices are downloaded from `models.dev`; Spotify artwork from Spotify's image server.

Everything else (shelf, clipboard history, notes, to-dos, timer stats) stays in the app's local preferences.
Clipboard entries that password managers mark as concealed are never saved.

## Performance

At rest FreeNotch uses 0% CPU and about 25 MB of memory. Hover detection is event-driven, now playing reacts to
the players' own notifications instead of polling, and meters and network requests run only while their tab is visible.

## Limitations

- **Media**: only Music and Spotify. Since macOS 15.4 third-party apps can't read what other players
  (browsers, VLC) are playing without workarounds.
- **Agents**: Codex shows "Not connected" until you install it and run `codex login`.
- **Temperatures** come from Apple Silicon sensors; on Intel Macs they show "–".
- **Not notarized**: see [INSTALL.md](INSTALL.md) for the first launch.

## Project layout

```
Sources/FreeNotch/
  App.swift              entry point, menu bar item, launch at login
  NotchController.swift  panel window, hover and open/close logic, tabs
  Views.swift            notch shape, header, Home, live activity, now playing
  NowPlaying.swift       Music and Spotify through AppleScript
  Shelf.swift            file shelf
  Agents.swift           Claude and Codex usage, cost scanner
  System.swift           CPU, GPU, RAM, disk, battery and temperature meters
  Tools.swift            timer and Pomodoro, notes, to-dos
  Clipboard.swift        clipboard history
  Screenshots.swift      debug-only README screenshot renderer
build.sh                 build, install, package
```

## Screenshots

The images in `docs/screenshots` use demo data. A debug build regenerates them offscreen, with no Screen Recording permission:

```bash
swift build && .build/debug/FreeNotch --screenshots docs/screenshots
```

## Credits

- [Atoll](https://github.com/rutmehta/Atoll) (MIT) by Rut Mehta: the tab layout and the approach to reading
  Claude and Codex usage and costs.
- [NotchNook](https://lo.cafe/notchnook) and [boring.notch](https://github.com/TheBoredTeam/boring.notch): the idea.

## License

[MIT](LICENSE)
