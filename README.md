# Moonlight for iOS, iPadOS and tvOS

[![CI](https://github.com/justindal/moonlight-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/justindal/moonlight-ios/actions/workflows/ci.yml)

A fork of [Moonlight for iOS/tvOS](https://github.com/moonlight-stream/moonlight-ios), the open source game streaming client for [Sunshine](https://github.com/LizardByte/Sunshine) and NVIDIA GameStream. Stream the games and apps on your PC to an iPhone, iPad, Mac or Apple TV.

This fork rebuilds the app's interface in SwiftUI and adds features for iPad, Mac and controller players. It tracks upstream and merges its changes regularly.

## What's different

### A new interface

- The home screen, game library, PC pages, pairing, onboarding and settings are rewritten in SwiftUI.
- The PC page shows the PC's details and lets you change stream options for it.
- Stream profiles: save sets of resolution, frame rate, bitrate, codec and audio settings, pick a default, and pick a profile per PC or per game.
- Touch and hold a game for its options, or pick a profile for one launch.
- A stream menu that gathers the in-stream settings into one panel.

### iPad and Mac

- Runs in resizable windows on iPad and as a native Mac Catalyst app. The video stays letterboxed as the window changes size.
- Auto full screen when a stream starts, with a setting to turn it off.
- A Stream menu in the menu bar, with keyboard shortcuts.
- Input is held while the stream window isn't focused, so typing in another window doesn't reach the PC.
- Optionally send system shortcuts like Command-Space to the PC, and swap Command and Control.
- External displays: the video plays on the display and the device keeps touch and controls.

### Controllers, touch and Apple Pencil

- Move around the whole app with a game controller on iPhone and iPad: the D-pad or stick moves, A opens, B goes back, X shows a game's options, Y searches and L1 and R1 switch tabs.
- DualSense adaptive triggers, light bar and motion, plus options for multiple controllers and Nintendo-style button layouts.
- An on-screen controls editor to move and resize the buttons and sticks, also reachable while playing.
- Apple Pencil support with pressure and tilt, double-tap and squeeze actions for eraser or right click (with Sunshine), and palm rejection.
- A bar above the on-screen keyboard with missing keys, sticky modifiers, F-keys and common shortcuts.

### Video and audio

- Spatial Audio: stereo, 5.1 and 7.1 play through the system renderer, so AirPods and other supported headphones spatialize them with head tracking. Audio stays smooth through late and missing packets.
- HDR, AV1 and 4:4:4 color, when the device and PC support them.
- An experimental Metal renderer with MetalFX upscaling, Picture in Picture and a stats overlay.
- Virtual display and render scale options for PCs running Apollo or Vibeshine.
- Low Power Mode and thermal adaptation that lower frame rate or bitrate.

### System integration

- A recent games widget, a Control Center control to start a game, and a Live Activity while streaming.
- Siri and Shortcuts actions to open a game.
- Recent games on the Apple TV top shelf.

## Requirements

- iOS, iPadOS or tvOS 18 or later, or macOS with Mac Catalyst.
- A PC running [Sunshine](https://github.com/LizardByte/Sunshine), or a fork such as Apollo or Vibeshine. NVIDIA GameStream still works on older setups.
- Xcode 27 to build.

## Building

1. Clone the repo with its submodule:

   ```bash
   git clone --recursive https://github.com/justindal/moonlight-ios.git
   ```

   If you cloned without `--recursive`, run `git submodule update --init --recursive`.

2. Download the prebuilt dependencies (SDL3, FFmpeg, opus and libexpat) into `libs/`:

   ```bash
   python3 setup-deps.py
   ```

   Run both commands again each time you pull. OpenSSL comes from Swift Package Manager, so Xcode fetches it on its own.

3. To build for the Mac, also build the Mac Catalyst slices, which the prebuilt release doesn't include yet. This takes a few minutes:

   ```bash
   ./build-catalyst-deps.sh
   ```

4. Open `Moonlight.xcodeproj` and pick a scheme: `Moonlight` for iPhone, iPad and Mac, or `Moonlight TV` for Apple TV.

From the command line:

```bash
xcodebuild -project Moonlight.xcodeproj -scheme Moonlight -destination "generic/platform=iOS Simulator" build CODE_SIGNING_ALLOWED=NO
```

If a build ran before `libs/` existed, it keeps failing on `SDL3.xcframework` until you clean the build folder.

### Running on your own device

The app and its extensions share data through an App Group, so each target needs your own signing:

1. Select the project in Xcode's sidebar and open **Signing & Capabilities**.
2. For each target (`Moonlight`, `MoonlightWidgetsExtension`, `Moonlight TV` and `MoonlightTopShelf`), pick your team and change the bundle identifier to something unique.
3. Replace the App Group `group.com.moonlight-stream.Moonlight` with one of your own, the same on every target.
4. Pick your device in the toolbar and run.

## Credits

Moonlight is made by the [Moonlight team](https://moonlight-stream.org) and its contributors. This fork builds on their work, and the streaming core is [moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c). For the official app, see the [App Store](https://apps.apple.com/us/app/moonlight-game-streaming/id1000551566), and for setup help and troubleshooting, see the [Moonlight wiki](https://github.com/moonlight-stream/moonlight-docs/wiki). Moonlight also has a [PC client](https://github.com/moonlight-stream/moonlight-qt) and an [Android client](https://github.com/moonlight-stream/moonlight-android).

Licensed under the GPLv3, like upstream. See [LICENSE.txt](LICENSE.txt).
