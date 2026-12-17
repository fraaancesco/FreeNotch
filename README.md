# FreeNotch

Free, open-source alternative to NotchNook for macOS 14+. It turns the notch into an interactive panel.

- Hover over the notch to open the panel: date and time, now playing (Music and Spotify) with controls, and a file shelf.
- While music is playing, a "live activity" shows the artwork and animated bars beside the notch.
- Drag files onto the shelf to keep them handy, then drag them back out or double-click to open them.
- Menu bar icon: launch at login, empty the shelf, quit.

## Build

```bash
./build.sh            # creates build/FreeNotch.app
./build.sh --install  # copies it to /Applications and launches it
```

The first time, macOS asks for permission to control Music and Spotify (Automation).
