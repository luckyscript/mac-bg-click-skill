---
name: bgclick-rev
description: macOS background-click and screen-click automation for Claude Code, OpenClaw, or Codex. Use when an agent needs to click the Mac screen by coordinates, list on-screen windows, post a click to a target PID/window without activating it, or reverse-engineer/reproduce a macOS app that uses CGEvent.postToPid / NSEvent.cgEvent / CGEventSetWindowLocation for background clicks.
---

# Background Click

This skill gives an agent a practical macOS click tool plus a reverse-engineering workflow for apps that click background windows without activating them.

## Quick Start

Use `scripts/macos-click.swift` from this skill directory. In sandboxed agents, prefer `swift -module-cache-path /tmp/bgclick-swift-module-cache ...` so Swift does not try to write compiler cache files under the user's home directory.

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windows
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windowshot --window 56789 --output /tmp/window.png
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click --x 500 --y 300
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click --x 500 --y 300 --button right --count 2
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick --pid 1234 --window 56789 --x 500 --y 300
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift axclick --pid 1234 --x 500 --y 300
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift smartclick --pid 1234 --window 56789 --x 500 --y 300
```

Coordinate convention: pass global macOS screen coordinates as used by CoreGraphics mouse events. For normal visible-screen clicks, use the `click` command first. Use `bgclick` only when a target PID and `CGWindowID` are known. `bgclick` automatically converts the screen point to a window-local point from the target window bounds; pass `--local-x/--local-y` only when you need to override that computed point.

If `bgclick` posts successfully but the target app does not respond, try `axclick`.
Some Chromium/CEF apps ignore `CGEvent.postToPid` background events but expose an
Accessibility action for the element under the requested point. `axclick` requires
Accessibility permission for the helper process that runs the Swift script.
If you want a Codex computer-use style background click flow, use `smartclick`.
It shows a short-lived cursor marker at the target point, tries `axclick` first,
and falls back to `bgclick` for apps that do not expose a pressable AX element.
If you need to inspect a background window without interrupting the user, use
`windowshot`. It captures a specific on-screen window to a PNG without bringing
that window to the front.

## Direct Screen Clicks

For ordinary foreground clicks, run:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click --x <screen-x> --y <screen-y> [--button left|right|other] [--count N]
```

The script posts `CGEvent` mouse down/up events to `.cghidEventTap`. The terminal or host app running the command must have macOS Accessibility permission.

Use `--dry-run` before sending real events:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click --x 500 --y 300 --dry-run
```

The `click` command warps the system cursor to the target point before posting the
click by default. Use `--no-warp` if you need the previous no-cursor-move behavior.
Use `--press-duration <seconds>` when an app ignores zero-duration down/up pairs.

## Window Discovery

List visible windows:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windows
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windows --pid <pid>
```

Use the printed `pid`, `window`, `bounds`, and `owner` values to choose a background-click target.

## Background Window Screenshots

Run:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windowshot --window <cg-window-id> --output /tmp/window.png
```

`windowshot` captures the target window directly with ScreenCaptureKit and writes
the result to a PNG file. This is useful when you want to verify a background
window's UI state without fronting it and without disturbing the user's active
workflow. The target window still needs to be on screen, and the host app needs
Screen Recording permission.

## Background PID Clicks

Run:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick --pid <pid> --window <cg-window-id> --x <screen-x> --y <screen-y>
```

Useful flags:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick --pid <pid> --window <cg-window-id> --x <screen-x> --y <screen-y> --press-duration 0.08
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick --pid <pid> --window <cg-window-id> --x <screen-x> --y <screen-y> --no-background-flag
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick --pid <pid> --window <cg-window-id> --x <screen-x> --y <screen-y> --no-cursor
```

The implementation follows the public-API pattern:

- Create an `NSEvent.mouseEvent(...)`.
- Extract `NSEvent.cgEvent`.
- Set `kCGMouseEventButtonNumber`, field `7` subtype value `3`, field `91`, and field `92`.
- Set screen location.
- Resolve the target window bounds and compute window-local location unless `--local-x/--local-y` are provided.
- Resolve private `CGEventSetWindowLocation` with `dlsym` and set window-local location.
- Set `CGEventFlags.maskCommand` when the target app is backgrounded.
- Post with `CGEvent.postToPid(_:)`.

If the target does not receive the click, verify Accessibility permission, Screen Recording permission if the workflow enumerates windows, target PID/window freshness, and whether the target view accepts synthetic events.

## Accessibility Clicks

Run:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift axclick --pid <pid> --x <screen-x> --y <screen-y>
```

`axclick` uses Accessibility hit-testing in the target process and performs
`AXPress` on the deepest pressable AX element at the point when one is exposed.
It is a pragmatic fallback for apps that ignore background `CGEvent.postToPid`
clicks. If macOS reports that Accessibility permission is required, grant
permission to the terminal, host app, or Swift helper process shown in System
Settings, then rerun the command.

## Smart Background Clicks

Run:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift smartclick --pid <pid> --window <cg-window-id> --x <screen-x> --y <screen-y>
```

`smartclick` is the closest match to a Codex computer-use style background click:
it shows a small visible cursor marker, tries an AX-based click first, and then
falls back to the lower-level `bgclick` event path. Use `--no-cursor` if you want
the click to be invisible, and `--dry-run` to inspect how the tool would resolve
the target before sending any real input.

## Reverse Engineering Workflow

When the user asks to understand a closed-source app's background-click mechanism, read `references/bgclick-research-workflow.md` and follow it phase by phase. Require IDA Pro with IDA MCP attached for binary analysis. Save research artifacts under `<workspace>/research/`.

Core facts to verify against the target:

- `CGEvent.postToPid(_:)` may be resolved through a dyld hash resolver, so `nm -u` may not show `_CGEventPostToPid`.
- Event synthesis is usually `NSEvent.mouseEvent(...)` followed by `NSEvent.cgEvent`.
- Field `3` is button number, field `7` is subtype value `3`, fields `91` and `92` are the target `CGWindowID`.
- The background dispatch flag is `CGEventFlags.maskCommand` (`0x00100000`), not non-coalesced (`0x00000100`).
- `CGEventSetWindowLocation` is private and should be resolved dynamically; document the risk when shipping.

## Safety

Only click coordinates and processes the user explicitly identifies or that are clearly part of the current task. Never use this skill for credential prompts, payment/checkout confirmation, destructive system actions, or bypassing access controls.
