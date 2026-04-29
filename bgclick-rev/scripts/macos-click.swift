#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

struct Config {
    var command = ""
    var x: Double?
    var y: Double?
    var localX: Double?
    var localY: Double?
    var pid: pid_t?
    var windowID: Int?
    var button = "left"
    var count = 1
    var interval = 0.06
    var dryRun = false
    var noBackgroundFlag = false
}

enum ToolError: Error, CustomStringConvertible {
    case usage(String)
    case runtime(String)

    var description: String {
        switch self {
        case .usage(let message), .runtime(let message):
            return message
        }
    }
}

func usage() -> String {
    """
    macos-click.swift

    Commands:
      windows [--pid PID]
      click   --x X --y Y [--button left|right|other] [--count N] [--interval SEC] [--dry-run]
      bgclick --pid PID --window WINDOW_ID --x X --y Y [--local-x X --local-y Y] [--button left|right|other] [--count N] [--dry-run] [--no-background-flag]

    Notes:
      - Coordinates are global CoreGraphics screen coordinates.
      - click posts to .cghidEventTap.
      - bgclick posts to the target PID and auto-computes window-local coordinates
        from WINDOW_ID bounds unless --local-x/--local-y are provided.
      - bgclick uses CGEventSetWindowLocation when available.
      - Accessibility permission is required for synthetic input.
    """
}

func parseArgs(_ args: [String]) throws -> Config {
    guard let command = args.first else {
        throw ToolError.usage(usage())
    }
    if command == "--help" || command == "-h" {
        throw ToolError.usage(usage())
    }

    var config = Config()
    config.command = command
    var index = 1

    func requireValue(_ key: String) throws -> String {
        guard index + 1 < args.count else {
            throw ToolError.usage("Missing value for \(key)\n\n\(usage())")
        }
        index += 1
        return args[index]
    }

    while index < args.count {
        let key = args[index]
        switch key {
        case "--x":
            config.x = Double(try requireValue(key))
        case "--y":
            config.y = Double(try requireValue(key))
        case "--local-x":
            config.localX = Double(try requireValue(key))
        case "--local-y":
            config.localY = Double(try requireValue(key))
        case "--pid":
            guard let value = Int32(try requireValue(key)) else {
                throw ToolError.usage("Invalid PID")
            }
            config.pid = value
        case "--window":
            guard let value = Int(try requireValue(key)) else {
                throw ToolError.usage("Invalid window ID")
            }
            config.windowID = value
        case "--button":
            config.button = try requireValue(key)
        case "--count":
            guard let value = Int(try requireValue(key)), value > 0 else {
                throw ToolError.usage("Invalid count")
            }
            config.count = value
        case "--interval":
            guard let value = Double(try requireValue(key)), value >= 0 else {
                throw ToolError.usage("Invalid interval")
            }
            config.interval = value
        case "--dry-run":
            config.dryRun = true
        case "--no-background-flag":
            config.noBackgroundFlag = true
        case "--help", "-h":
            throw ToolError.usage(usage())
        default:
            throw ToolError.usage("Unknown argument: \(key)\n\n\(usage())")
        }
        index += 1
    }

    return config
}

func mouseButton(_ name: String) throws -> CGMouseButton {
    switch name {
    case "left":
        return .left
    case "right":
        return .right
    case "other", "middle":
        return .center
    default:
        throw ToolError.usage("Unsupported button: \(name)")
    }
}

func eventTypes(for button: CGMouseButton) -> (down: CGEventType, up: CGEventType) {
    switch button {
    case .left:
        return (.leftMouseDown, .leftMouseUp)
    case .right:
        return (.rightMouseDown, .rightMouseUp)
    default:
        return (.otherMouseDown, .otherMouseUp)
    }
}

func requirePoint(_ config: Config) throws -> CGPoint {
    guard let x = config.x, let y = config.y else {
        throw ToolError.usage("Missing --x and --y\n\n\(usage())")
    }
    return CGPoint(x: x, y: y)
}

func listWindows(pid filterPID: pid_t?) throws {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
        throw ToolError.runtime("CGWindowListCopyWindowInfo returned no window data")
    }

    for item in info {
        let ownerPID = item[kCGWindowOwnerPID as String] as? pid_t ?? 0
        if let filterPID, ownerPID != filterPID {
            continue
        }

        let number = item[kCGWindowNumber as String] as? Int ?? 0
        let owner = item[kCGWindowOwnerName as String] as? String ?? ""
        let title = item[kCGWindowName as String] as? String ?? ""
        let layer = item[kCGWindowLayer as String] as? Int ?? 0
        let boundsDict = item[kCGWindowBounds as String] as? NSDictionary
        var bounds = CGRect.zero
        if let boundsDict {
            CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds)
        }

        print("pid=\(ownerPID) window=\(number) layer=\(layer) bounds=\(bounds) owner=\"\(owner)\" title=\"\(title)\"")
    }
}

func windowBounds(windowID: Int) throws -> CGRect {
    guard windowID >= 0 && windowID <= Int(UInt32.max) else {
        throw ToolError.usage("Invalid window ID")
    }

    guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowID)) as? [[String: Any]],
          let item = info.first else {
        throw ToolError.runtime("Could not read bounds for window \(windowID)")
    }

    guard let boundsDict = item[kCGWindowBounds as String] as? NSDictionary else {
        throw ToolError.runtime("Window \(windowID) has no bounds")
    }

    var bounds = CGRect.zero
    guard CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds) else {
        throw ToolError.runtime("Could not parse bounds for window \(windowID)")
    }
    return bounds
}

func resolveWindowLocalPoint(config: Config, screenPoint: CGPoint) throws -> CGPoint {
    if let localX = config.localX, let localY = config.localY {
        return CGPoint(x: localX, y: localY)
    }

    guard let windowID = config.windowID else {
        throw ToolError.usage("bgclick requires --window\n\n\(usage())")
    }

    let bounds = try windowBounds(windowID: windowID)
    return CGPoint(
        x: config.localX ?? (screenPoint.x - bounds.origin.x),
        y: config.localY ?? (screenPoint.y - bounds.origin.y)
    )
}

func postDirectClick(_ config: Config) throws {
    let point = try requirePoint(config)
    let button = try mouseButton(config.button)
    let types = eventTypes(for: button)
    let source = CGEventSource(stateID: .hidSystemState)

    if config.dryRun {
        print("dry-run direct click point=\(point) button=\(config.button) count=\(config.count)")
        return
    }

    for clickIndex in 1...config.count {
        guard let down = CGEvent(mouseEventSource: source, mouseType: types.down, mouseCursorPosition: point, mouseButton: button),
              let up = CGEvent(mouseEventSource: source, mouseType: types.up, mouseCursorPosition: point, mouseButton: button) else {
            throw ToolError.runtime("Failed to create CGEvent")
        }

        down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
        up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)

        if clickIndex < config.count {
            Thread.sleep(forTimeInterval: config.interval)
        }
    }
}

typealias CGEventSetWindowLocationFn = @convention(c) (CGEvent, CGPoint) -> Void

func setWindowLocationIfAvailable(_ event: CGEvent, _ point: CGPoint) {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else {
        return
    }
    let fn = unsafeBitCast(symbol, to: CGEventSetWindowLocationFn.self)
    fn(event, point)
}

func nsEventType(for eventType: CGEventType) -> NSEvent.EventType {
    switch eventType {
    case .leftMouseDown:
        return .leftMouseDown
    case .leftMouseUp:
        return .leftMouseUp
    case .rightMouseDown:
        return .rightMouseDown
    case .rightMouseUp:
        return .rightMouseUp
    case .otherMouseDown:
        return .otherMouseDown
    case .otherMouseUp:
        return .otherMouseUp
    default:
        return .leftMouseDown
    }
}

func makeBackgroundEvent(config: Config, type: CGEventType, clickState: Int) throws -> CGEvent {
    let screenPoint = try requirePoint(config)
    let localPoint = try resolveWindowLocalPoint(config: config, screenPoint: screenPoint)
    let button = try mouseButton(config.button)
    guard let pid = config.pid, let windowID = config.windowID else {
        throw ToolError.usage("bgclick requires --pid and --window\n\n\(usage())")
    }

    let app = NSRunningApplication(processIdentifier: pid)
    let isBackground = !(app?.isActive ?? false)
    let flags: NSEvent.ModifierFlags = (isBackground && !config.noBackgroundFlag) ? [.command] : []
    let uptime = ProcessInfo.processInfo.systemUptime

    guard let nsEvent = NSEvent.mouseEvent(
        with: nsEventType(for: type),
        location: screenPoint,
        modifierFlags: flags,
        timestamp: uptime,
        windowNumber: windowID,
        context: nil,
        eventNumber: clickState,
        clickCount: clickState,
        pressure: type == eventTypes(for: button).down ? 1.0 : 0.0
    ), let event = nsEvent.cgEvent else {
        throw ToolError.runtime("Failed to create NSEvent.cgEvent")
    }

    event.location = screenPoint
    event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
    event.setIntegerValueField(CGEventField(rawValue: 7)!, value: 3)
    event.setIntegerValueField(CGEventField(rawValue: 91)!, value: Int64(windowID))
    event.setIntegerValueField(CGEventField(rawValue: 92)!, value: Int64(windowID))
    if isBackground && !config.noBackgroundFlag {
        event.flags = .maskCommand
    }
    event.timestamp = CGEventTimestamp(uptime * 1_000_000_000)
    setWindowLocationIfAvailable(event, localPoint)

    return event
}

func postBackgroundClick(_ config: Config) throws {
    guard let pid = config.pid else {
        throw ToolError.usage("bgclick requires --pid\n\n\(usage())")
    }
    let point = try requirePoint(config)
    let local = try resolveWindowLocalPoint(config: config, screenPoint: point)
    var eventConfig = config
    eventConfig.localX = local.x
    eventConfig.localY = local.y

    let button = try mouseButton(config.button)
    let types = eventTypes(for: button)

    if config.dryRun {
        print("dry-run bgclick pid=\(pid) window=\(config.windowID ?? 0) point=\(point) local=\(local) button=\(config.button) count=\(config.count)")
        return
    }

    for clickIndex in 1...config.count {
        let down = try makeBackgroundEvent(config: eventConfig, type: types.down, clickState: clickIndex)
        let up = try makeBackgroundEvent(config: eventConfig, type: types.up, clickState: clickIndex)
        down.postToPid(pid)
        up.postToPid(pid)

        if clickIndex < config.count {
            Thread.sleep(forTimeInterval: config.interval)
        }
    }
}

do {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    if rawArgs.first == "--help" || rawArgs.first == "-h" {
        print(usage())
        exit(0)
    }

    let config = try parseArgs(rawArgs)
    switch config.command {
    case "windows":
        try listWindows(pid: config.pid)
    case "click":
        try postDirectClick(config)
    case "bgclick":
        try postBackgroundClick(config)
    default:
        throw ToolError.usage("Unknown command: \(config.command)\n\n\(usage())")
    }
} catch let error as ToolError {
    fputs("\(error.description)\n", stderr)
    exit(2)
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
