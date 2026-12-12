# AGENTS.md

Guidance for coding agents working in this repo. `CLAUDE.md` imports this file.

## Project

Moonlight for iOS, iPadOS and tvOS: a game streaming client for Sunshine and NVIDIA GameStream.
Objective-C, UIKit and storyboards, with a little Swift (X1Kit). C streaming core in `moonlight-common/moonlight-common-c`.

## Layout

- `Limelight/`: app sources, shared by both targets (`#if TARGET_OS_TV` for platform splits)
  - `AppDelegate`: Core Data stack and app-level setup
  - `SceneDelegate`: owns the window, loads the storyboard, handles home screen quick actions
  - `ViewControllers/`, `Stream/` (video/audio), `Input/`, `Network/`, `Database/`, `Crypto/`
- `Moonlight TV/`: tvOS `Info.plist`, `main.m`, `Base.lproj/Main.storyboard`, `Settings.bundle`
- `iPhone.storyboard`, `iPad.storyboard`, `Launch Screen.xib`: iOS UI at the repo root
- `moonlight-common/moonlight-common-c`, `X1Kit`: git submodules
- `libs/`: prebuilt SDL3, FFmpeg, opus, libexpat (gitignored, fetched by `setup-deps.py`)
- OpenSSL comes from Swift Package Manager

## Targets and schemes

| Scheme | Platform | Info.plist | Storyboard |
| --- | --- | --- | --- |
| `Moonlight` | iOS / iPadOS | `Limelight/Limelight-Info.plist` | `iPhone` or `iPad`, picked in `SceneDelegate` |
| `Moonlight TV` | tvOS | `Moonlight TV/Info.plist` | `Main` |

Both targets compile most of `Limelight/`. A new source file must be added to the Sources phase of both targets unless it is platform specific. Always check that both targets still build.

The app uses the UIScene lifecycle. Don't add `UIMainStoryboardFile`, and don't use `keyWindow`, `UIApplication.windows` or the app delegate's `window`; use `self.view.window` or `[SceneDelegate activeWindow]`.

## Setup

```bash
git submodule update --init --recursive
python3 setup-deps.py
```

Run both again after pulling. For the Mac, also run `./build-catalyst-deps.sh`: the prebuilt release has no Mac Catalyst slices yet, so it builds them into `libs/` (takes a few minutes). If a build ran before `libs/` existed, it keeps failing on `SDL3.xcframework` until you clean or use a fresh derived data path.

## Building

```bash
xcodebuild -project Moonlight.xcodeproj -scheme Moonlight -destination "generic/platform=iOS Simulator" build CODE_SIGNING_ALLOWED=NO
xcodebuild -project Moonlight.xcodeproj -scheme "Moonlight TV" -destination "generic/platform=tvOS Simulator" build CODE_SIGNING_ALLOWED=NO
xcodebuild -project Moonlight.xcodeproj -scheme Moonlight -destination "generic/platform=macOS,variant=Mac Catalyst" build CODE_SIGNING_ALLOWED=NO
```

CI (`.github/workflows/ci.yml`) builds both schemes in Debug and Release. There is no unit test target.

### Xcode MCP

Xcode's MCP bridge lets agents build, run and read diagnostics through Xcode. Add it once per machine:

```bash
claude mcp add xcode -- xcrun mcpbridge
```

Xcode must be open with the project loaded. Prefer it over raw `xcodebuild` when it's available.

## Git conventions

- Branches: conventional names, such as `feat/…`, `fix/…`, `chore/…`, `refactor/…`, `docs/…`. Never prefix with `claude/`.
- Commits: Conventional Commits, all lowercase, short and simple, such as `feat: adopt uiscene lifecycle`. No body unless it's really needed.
- No `Co-Authored-By` trailers.
- Commit only files the change needs. Keep `project.pbxproj` and plist diffs minimal: don't let tools re-sort or reformat them.
- Don't push or open pull requests unless asked. Remotes: `origin` is upstream `moonlight-stream/moonlight-ios`; the user's fork is `justindal/moonlight-ios`.
