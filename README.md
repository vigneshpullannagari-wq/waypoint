# Waypoint

A free, open-source iPhone location changer that runs **on the phone itself**: no computer after setup, no jailbreak, no subscription, nothing uploaded.

Based on [Locus](https://github.com/ChrisMack32/Locus) by ChrisMack32 (MIT licence). The location engine is unchanged; the interface was redesigned and features were added.

**Setup:** see [SETUP.md](SETUP.md).

## Features

- **Teleport** by tapping the map, searching a place, or pasting coordinates (`17.385, 78.4867`)
- **Pin card** with the street address, save to Places, route here, copy coordinates
- **Routes** on real roads (walk / run / cycle / drive), with distance and time, a progress bar, pause/resume, and repeat
- **Draw your own path**, or import / share GPX files
- **Joystick** with an adjustable speed, plus **Auto-walk**: let go and it keeps walking that way until you tap Stop walking
- **Walk there / Cycle there / Drive there**: drop a pin and travel there along real roads, hands-free, from your spoofed or real location
- **Lock**: freeze your location so nothing moves it; if the connection drops, it's put back when you open the app
- **Works without Wi-Fi**: on mobile data it walks you through switching data off for a few seconds while it connects, then back on
- **Name places** when you save them, rename them later, and save recent spots
- **Speed control** from 0.5× to 3× for routes and the joystick
- **Natural GPS drift** (optional): a small wobble while standing still, like a real signal
- **Places**: saved spots and recent teleports
- **Light / dark / system** theme
- Background keep-alive and automatic reconnect, with a notification if the spoof drops

## What changed from Locus

- **No more frozen screen.** Connecting to the location service now happens in the background, so the screen doesn't freeze while it connects.
- **Simpler layout.** Search sits at the top, with map buttons on the side. One card at the bottom shows what matters right now (pick a place, the pin you dropped, or what's live), and a tab row underneath has Places / Routes / Joystick / Settings.
- **Fewer surprises.** Search results no longer get saved as favourites automatically.
- **New features:** pause/resume/repeat, speed control, GPS drift, coordinate search, recent searches, reverse-geocoded addresses, and theme choice.
- **Safer stop.** Pressing Stop while a connection is still starting can't leave you spoofed by accident.
- **Free cloud build.** A GitHub Actions workflow builds the IPA on GitHub's free Mac machines and checks the location library's SHA-256 fingerprint first.

## How it works

Waypoint uses the MIT-licensed [idevice](https://github.com/jkcoxson/idevice) library to talk to Apple's developer location service (the same service Xcode uses) through LocalDevVPN's on-device tunnel. Every app on the phone that asks iOS for the location sees the new spot.

On iOS 27 the one-time pairing happens on the phone (Settings › Privacy & Security › Developer Mode › Pair with Host).

## Privacy & security

- No analytics, no accounts, no servers. Saved places stay on the phone.
- Place search and addresses use Apple Maps, the same as the Maps app.
- You build the app yourself from this source and sign it with your own Apple ID, so nobody else's build is involved.
- The only binary piece is `libidevice_ffi.a`. The build downloads it from the Locus repository at a fixed commit and refuses it unless the SHA-256 matches `05e6f58f082ee9f866a60763debe9b016e003005d424ac227b8d459686a2b575`.

## Build on a Mac instead (optional)

```bash
brew install xcodegen
curl -fL -o Vendor/idevice/libidevice_ffi.a \
  https://raw.githubusercontent.com/ChrisMack32/Locus/bd0c1c39509ddc76ffe2c295624df903132b556f/Vendor/idevice/libidevice_ffi.a
shasum -a 256 Vendor/idevice/libidevice_ffi.a   # must match the value above
xcodegen generate
open Locus.xcodeproj   # pick your team under Signing & Capabilities, then Run
```

Apps installed straight from Xcode with a free Apple ID expire after 7 days, and only Xcode can renew them. Installing through SideStore lets you refresh them on the phone instead.

## Limits

- Pokémon GO and some other games run their own checks and reject this kind of location.
- Free Apple ID: refresh in SideStore once a week.

## Licence

MIT (see LICENSE). Original work © ChrisMack32 (Locus); modifications © 2026 Vignesh. `Vendor/idevice` is MIT-licensed idevice.
