# mac-bg-click-skill

A portable agent skill for macOS mouse automation and background-click reverse
engineering.

The skill contains:

- A runnable Swift helper for screen clicks, window discovery, and PID-targeted
  background clicks.
- A structured reverse-engineering workflow for reproducing the
  `NSEvent.cgEvent` + `CGEvent.postToPid(_:)` background-click pattern.
- An OpenAI agent descriptor for tools that can read skill metadata.

This repository is intended for Claude Code, OpenClaw, Codex, and similar local
coding agents that can load skill directories.

## Repository Layout

```text
bgclick-rev/
  SKILL.md                                  Skill instructions loaded by agents
  agents/openai.yaml                       OpenAI-facing skill metadata
  references/bgclick-research-workflow.md  Detailed binary-analysis workflow
  scripts/macos-click.swift                macOS click and window helper
```

## Install

Copy or symlink the `bgclick-rev` directory into your agent's skills directory.

For Codex, one common layout is:

```bash
mkdir -p "$CODEX_HOME/skills"
cp -R bgclick-rev "$CODEX_HOME/skills/"
```

If `CODEX_HOME` is not set, use your Codex configuration directory instead.
The important part is that the installed directory contains `SKILL.md` at its
root.

## Requirements

- macOS.
- Swift toolchain from Xcode or Command Line Tools.
- Accessibility permission for the terminal or host app that runs synthetic
  clicks.
- Screen Recording permission when enumerating windows in workflows that need
  complete window metadata.
- IDA Pro with IDA MCP attached for the binary reverse-engineering workflow.

## Quick Start

Run commands from inside the `bgclick-rev` directory. The explicit module cache
path keeps Swift from writing compiler cache files under the user's home
directory in sandboxed agent sessions.

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windows
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click --x 500 --y 300
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click --x 500 --y 300 --button right --count 2
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick --pid 1234 --window 56789 --x 500 --y 300
```

Use `--dry-run` before sending real events:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click --x 500 --y 300 --dry-run
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick --pid 1234 --window 56789 --x 500 --y 300 --dry-run
```

## Commands

### `windows`

Lists visible windows with their owning PID, `CGWindowID`, layer, bounds, owner,
and title.

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windows
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift windows --pid <pid>
```

Use this output to choose the `--pid` and `--window` values for `bgclick`.

### `click`

Posts a normal foreground click to `.cghidEventTap`.

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift click \
  --x <screen-x> \
  --y <screen-y> \
  --button left \
  --count 1
```

Coordinates are global CoreGraphics screen coordinates.

### `bgclick`

Posts a mouse event directly to a target process with `CGEvent.postToPid(_:)`.

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick \
  --pid <pid> \
  --window <cg-window-id> \
  --x <screen-x> \
  --y <screen-y>
```

The helper reads the target window bounds and converts the screen-space point to
window-local coordinates before calling private `CGEventSetWindowLocation` when
that symbol is available. You can override the computed local point when needed:

```bash
swift -module-cache-path /tmp/bgclick-swift-module-cache scripts/macos-click.swift bgclick \
  --pid <pid> \
  --window <cg-window-id> \
  --x <screen-x> \
  --y <screen-y> \
  --local-x <window-local-x> \
  --local-y <window-local-y>
```

When the target process is backgrounded, the helper sets
`CGEventFlags.maskCommand` unless `--no-background-flag` is supplied.

## Reverse-Engineering Workflow

Use the reverse-engineering workflow when a user points at a closed-source macOS
app that clicks background windows and wants a Swift reproduction.

The workflow is documented in
`bgclick-rev/references/bgclick-research-workflow.md`. It covers:

- Target app triage and Mach-O metadata capture.
- `CGWindowList`, Accessibility, and ScreenCaptureKit call-site audits.
- Swift async continuation frame mapping.
- Dyld hash resolver identification.
- `CGEvent` field mapping.
- Swift reproduction guidance.
- VM regression testing with a simple EchoApp target.
- Final report structure.

Research artifacts should be written under `<workspace>/research/`, including
`FINAL-REPORT.md`, `SHARED-CONTEXT.md`, `frame-map.md`, per-function
`sub_<addr>-<label>.md` notes, and one finding file per open question.

## Important Implementation Notes

The background-click helper follows this public-API shape:

1. Create an `NSEvent.mouseEvent(...)`.
2. Extract `NSEvent.cgEvent`.
3. Set the button field, subtype field `7`, and target-window fields `91` and
   `92`.
4. Set the screen location.
5. Compute the window-local point from `CGWindowListCopyWindowInfo` bounds.
6. Resolve `CGEventSetWindowLocation` with `dlsym` and apply the local point
   when available.
7. Set `CGEventFlags.maskCommand` for background targets unless disabled.
8. Post with `CGEvent.postToPid(_:)`.

`CGEventSetWindowLocation` is private. Treat it as an interoperability detail,
document the shipping risk, and test on the macOS versions you intend to
support.

## Safety

Only use this skill on coordinates, windows, and processes the user has
explicitly identified or that are clearly part of the current task.

Do not use it for credential prompts, payment or checkout confirmation,
destructive system actions, or bypassing access controls.

## License

This repository describes a workflow and includes original Swift helper code.
It does not include bytes, addresses, or decompiled output from any
closed-source application. Users are responsible for complying with licenses and
laws that apply to the software they analyze.
