# Background-Click Reverse-Engineering Workflow

Use this reference when the user points at a closed-source macOS app that clicks background windows and wants a 1:1 Swift reproduction. Require IDA Pro with IDA MCP attached; if IDA MCP is unavailable, stop and explain that binary-level evidence cannot be collected.

## Deliverables

Write these artifacts under `<workspace>/research/`:

- `FINAL-REPORT.md`: behavior spec, evidence table, reproduction diff, code changes, VM test plan.
- `findings/Q<N>-<slug>.md`: one file per open question.
- `sub_<addr>-<label>.md`: one file per decompiled function.
- `SHARED-CONTEXT.md`: target paths, architectures, signing, bundle IDs, IDA MCP mappings, and verified priors.
- `frame-map.md`: Swift async task frame offsets and meanings.
- `impl-research.md`: empirical VM test log.

## Priors To Verify

1. The click path posts with `CGEvent.postToPid(_:)`; Mach-O imports may hide this behind a dyld-walking hash resolver.
2. The event is built with `NSEvent.mouseEvent(...)`, then `NSEvent.cgEvent`.
3. Explicit integer fields: `3` button number, `7` subtype value `3`, `91` target window ID, `92` same target window ID.
4. Location pipeline: set screen location, read back location, compute window-local point by subtracting window rect origin, call private `CGEventSetWindowLocation`.
5. Background dispatch flag is `CGEventFlags.maskCommand` (`0x00100000`) when target app is not active.
6. `CGWindowID` comes from `CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)` filtered by `kCGWindowOwnerPID`.
7. `NSEvent.cgEvent` auto-fills fields `0, 1, 2, 41, 43, 44, 50, 51, 55, 59, 102, 108`; avoid double-writing them in the reproduction.
8. Activation is not part of the click path. Audit `activateIgnoringOtherApps:`, AX frontmost setters, and SLS/CGS calls separately.
9. A background `postToPid` click can make the target `NSWindow` key without making the target `NSApplication` active.

## Phase 0: Workspace And Target Triage

1. Locate the target `.app`, main executable, nested helper apps, and CLI/client binaries.
2. Run `codesign -d --entitlements - <exe>` and `nm -u <exe> | rg '_CGEvent|_AXUIElement|_CGWindowList|_dlsym|_dlopen'`.
3. Open relevant Mach-Os in IDA and verify IDA MCP instance-to-binary mappings.
4. Write `research/SHARED-CONTEXT.md` with binary paths, architectures, signing, bundle IDs, IDA MCP ports, and the rule that every decompiled function gets a `research/sub_<addr>-<label>.md` file.

## Phase 1: CG/AX Call-Site Audit

Trace upward from these symbols in the service binary:

- `_CGWindowListCopyWindowInfo`
- `_CGWindowListCreateDescriptionFromArray`
- `_kCGWindowOwnerPID`
- `_AXUIElementPerformAction`
- `_AXUIElementSetAttributeValue`
- `_AXUIElementCopyElementAtPosition`
- `_CGPreflightScreenCaptureAccess`
- `_CGRequestScreenCaptureAccess`
- `SCScreenshotManager`

Group hits by subsystem: window enum, PID match, AX lookup, click dispatch, screencap, filter. Identify the function that logs or handles "Dispatch click to element %ld." Record its address as `SYNTH_ENTRY`.

## Phase 2: Async Continuation Chain

From `SYNTH_ENTRY`, walk the Swift async chain:

```text
dispatchClick -> allocator(about 896 bytes) -> continuation hops -> synthesizer
```

For each hop, write a `sub_<addr>-<label>.md` file with a trimmed Hex-Rays excerpt, a field-offset table, and one-line Swift equivalent. Merge writes into `frame-map.md`, including button index, click count, flipY, window rect, screen-space coordinates, window-local coordinates, `CGWindowID`, and target active state.

## Phase 3: Dyld Hash Resolver

Find wrappers shaped like:

```c
if (qword_once != -1) swift_once(&qword_once, resolver);
return off_resolved_fnptr(...);
```

For each resolver, record magic hashes, image hash tables, and live `dlsym` cross-checks. Expected mappings to verify:

- `CGEventSetIntegerValueField`
- `CGEventSetLocation`
- `CGEventSetWindowLocation`
- `CGEventGetLocation`
- `CGEventSetFlags`
- `CGEventSetTimestamp`
- `CGEventPostToPid`

## Phase 4: CGEvent Field Map

Extract every `setIntegerValueField(field_id, value_expr)` call and build `findings/cgevent-fields.md`:

| Field | Meaning | Expected Source |
| ---: | --- | --- |
| 3 | `kCGMouseEventButtonNumber` | explicit |
| 7 | `kCGMouseEventSubtype` | explicit value `3` |
| 91 | `kCGMouseEventWindowUnderMousePointer` | explicit target `CGWindowID` |
| 92 | `kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent` | explicit target `CGWindowID` |

Mark unexplained writes as open questions.

## Phase 5: Open Questions

Create `open-questions.md` and one `findings/Q<N>-<slug>.md` per ambiguity. Common questions:

- Which continuation writes `CGWindowID`?
- Which wrapper resolves `CGEventSetWindowLocation`?
- What exact field/value/address pairs are used?
- Is the flags immediate `0x100000` and how is the background condition selected?
- What is the exact location pipeline order?
- Are activation APIs on the click path?

## Phase 6: Swift Reproduction

Implement `Sources/<Module>/BackgroundClicker.swift` using public AppKit/CoreGraphics APIs plus `dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation")`. Preserve these naming rules:

- Name the command flag `backgroundDispatchFlag`.
- Use `CGEventFlags.maskCommand`.
- Do not call `0x100000` non-coalesced.
- Generate a synthetic event number with a process-global counter or uptime-derived value.

Use `scripts/macos-click.swift` in this skill as a minimal executable reference for event construction and posting.

## Phase 7: VM Test Harness

Create a 500x500 red SwiftUI `EchoApp` with a tap counter and bundle ID `com.demo.EchoApp`. Run in a VM with needed TCC grants. Append runs to `impl-research.md`:

```text
run <n> windowNumber=<id> screen=(x,y) windowLocal=(x,y) isActive=<bool> result=<pass|fail>
```

Pass criteria: target counter increments, clicker remains frontmost, target `NSApp.isActive` remains false, and only `NSWindowDidBecomeKeyNotification` fires in the target.

## Phase 8: Final Report

Write `FINAL-REPORT.md` with:

1. 1:1 behavior spec.
2. Evidence table.
3. Reproduction diff marked `equivalent`, `needs-change`, or `unknown`.
4. Code change list.
5. VM regression test plan.
6. Low-priority unresolved questions.
7. Ship/defer decision matrix.
