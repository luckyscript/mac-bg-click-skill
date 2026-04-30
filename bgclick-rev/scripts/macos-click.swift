#!/usr/bin/env swift

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct Config {
    var command = ""
    var x: Double?
    var y: Double?
    var outputPath: String?
    var localX: Double?
    var localY: Double?
    var pid: pid_t?
    var windowID: Int?
    var button = "left"
    var count = 1
    var interval = 0.06
    var pressDuration = 0.03
    var noWarp = false
    var noCursor = false
    var cursorDuration = 0.35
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
      windowshot --window WINDOW_ID --output PATH [--dry-run]
      click   --x X --y Y [--button left|right|other] [--count N] [--interval SEC] [--press-duration SEC] [--dry-run] [--no-warp]
      bgclick --pid PID --window WINDOW_ID --x X --y Y [--local-x X --local-y Y] [--button left|right|other] [--count N] [--interval SEC] [--press-duration SEC] [--dry-run] [--no-background-flag] [--no-cursor]
      axclick --pid PID --x X --y Y [--dry-run] [--no-cursor]
      smartclick --pid PID --window WINDOW_ID --x X --y Y [--dry-run] [--no-cursor]

    Notes:
      - Coordinates are global CoreGraphics screen coordinates.
      - windowshot captures a specific on-screen window to a PNG without fronting it.
      - click posts to .cghidEventTap.
      - bgclick posts to the target PID and auto-computes window-local coordinates
        from WINDOW_ID bounds unless --local-x/--local-y are provided.
      - bgclick uses CGEventSetWindowLocation when available.
      - axclick uses Accessibility hit-testing and AXPress on the target process.
      - smartclick shows a small cursor marker and tries axclick before bgclick.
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
        case "--output":
            config.outputPath = try requireValue(key)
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
        case "--press-duration":
            guard let value = Double(try requireValue(key)), value >= 0 else {
                throw ToolError.usage("Invalid press duration")
            }
            config.pressDuration = value
        case "--no-warp":
            config.noWarp = true
        case "--no-cursor":
            config.noCursor = true
        case "--cursor-duration":
            guard let value = Double(try requireValue(key)), value >= 0 else {
                throw ToolError.usage("Invalid cursor duration")
            }
            config.cursorDuration = value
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

func requireOutputPath(_ config: Config) throws -> String {
    guard let outputPath = config.outputPath, !outputPath.isEmpty else {
        throw ToolError.usage("Missing --output\n\n\(usage())")
    }
    return outputPath
}

func writePNG(_ image: CGImage, to outputPath: String) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw ToolError.runtime("Failed to encode PNG data")
    }
    let url = URL(fileURLWithPath: outputPath)
    try data.write(to: url)
}

@available(macOS 14.0, *)
func captureWindowImageAsync(windowID: Int) async throws -> CGImage {
    let bounds = try windowBounds(windowID: windowID)
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let window = content.windows.first(where: { Int($0.windowID) == windowID }) else {
        throw ToolError.runtime("Window \(windowID) was not found in ScreenCaptureKit shareable content")
    }

    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    config.width = max(Int(bounds.width.rounded()), 1)
    config.height = max(Int(bounds.height.rounded()), 1)
    config.showsCursor = false

    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
}

func captureWindowImage(windowID: Int) throws -> CGImage {
    guard #available(macOS 14.0, *) else {
        throw ToolError.runtime("windowshot requires macOS 14 or newer")
    }

    let bounds = try windowBounds(windowID: windowID)
    if bounds.isEmpty {
        throw ToolError.runtime("Window \(windowID) has empty bounds")
    }

    let group = DispatchGroup()
    group.enter()
    var result: Result<CGImage, Error>?
    Task {
        defer { group.leave() }
        do {
            result = .success(try await captureWindowImageAsync(windowID: windowID))
        } catch {
            result = .failure(error)
        }
    }
    group.wait()

    switch result {
    case .success(let image):
        return image
    case .failure(let error):
        throw ToolError.runtime("Failed to capture window \(windowID). Check Screen Recording permission and that the window is still on screen. Underlying error: \(error)")
    case nil:
        throw ToolError.runtime("Failed to capture window \(windowID) for an unknown reason")
    }
}

func captureWindowShot(_ config: Config) throws {
    guard let windowID = config.windowID else {
        throw ToolError.usage("windowshot requires --window\n\n\(usage())")
    }
    let outputPath = try requireOutputPath(config)
    if config.dryRun {
        let bounds = try windowBounds(windowID: windowID)
        print("dry-run windowshot window=\(windowID) bounds=\(bounds) output=\"\(outputPath)\"")
        return
    }

    let image = try captureWindowImage(windowID: windowID)
    try writePNG(image, to: outputPath)
    print("saved windowshot window=\(windowID) output=\"\(outputPath)\"")
}

func axStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
          let value else {
        return ""
    }
    return String(describing: value)
}

func axArrayAttribute(_ element: AXUIElement, _ attribute: CFString) -> [Any] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
          let value,
          let array = value as? [Any] else {
        return []
    }
    return array
}

func axActions(_ element: AXUIElement) -> [String] {
    var actions: CFArray?
    guard AXUIElementCopyActionNames(element, &actions) == .success,
          let actions else {
        return []
    }
    return (actions as! [Any]).map { String(describing: $0) }
}

func axCGPointValue(_ element: AXUIElement, _ attribute: CFString) -> CGPoint? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
          let value, CFGetTypeID(value) == AXValueGetTypeID() else {
        return nil
    }
    var point = CGPoint.zero
    guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else {
        return nil
    }
    return point
}

func axCGSizeValue(_ element: AXUIElement, _ attribute: CFString) -> CGSize? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
          let value, CFGetTypeID(value) == AXValueGetTypeID() else {
        return nil
    }
    var size = CGSize.zero
    guard AXValueGetValue(value as! AXValue, .cgSize, &size) else {
        return nil
    }
    return size
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let position = axCGPointValue(element, kAXPositionAttribute as CFString),
          let size = axCGSizeValue(element, kAXSizeAttribute as CFString) else {
        return nil
    }
    return CGRect(origin: position, size: size)
}

func axElementSummary(_ element: AXUIElement) -> String {
    let role = axStringAttribute(element, kAXRoleAttribute as CFString)
    let title = axStringAttribute(element, kAXTitleAttribute as CFString)
    let description = axStringAttribute(element, kAXDescriptionAttribute as CFString)
    let actions = axActions(element).joined(separator: ",")
    return "role=\"\(role)\" title=\"\(title)\" description=\"\(description)\" actions=\"\(actions)\""
}

func deepestPressableElement(_ element: AXUIElement, at point: CGPoint, depth: Int = 0) -> AXUIElement? {
    if depth > 12 {
        return axActions(element).contains(kAXPressAction as String) ? element : nil
    }

    for child in axArrayAttribute(element, kAXChildrenAttribute as CFString).reversed() {
        guard CFGetTypeID(child as CFTypeRef) == AXUIElementGetTypeID() else {
            continue
        }
        let childElement = child as! AXUIElement
        if let frame = axFrame(childElement), !frame.contains(point) {
            continue
        }
        if let nested = deepestPressableElement(childElement, at: point, depth: depth + 1) {
            return nested
        }
    }

    return axActions(element).contains(kAXPressAction as String) ? element : nil
}

func showCursorMarker(at point: CGPoint, duration: Double) {
    guard duration > 0 else {
        return
    }

    let size: CGFloat = 28
    let screenFrame = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: point.x, y: $0.frame.maxY - point.y)) })?.frame ?? NSScreen.main?.frame ?? .zero
    let origin = CGPoint(x: point.x - size / 2, y: screenFrame.maxY - point.y - size / 2)
    let panel = NSPanel(
        contentRect: CGRect(origin: origin, size: CGSize(width: size, height: size)),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.ignoresMouseEvents = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

    final class CursorView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.systemPink.withAlphaComponent(0.18).setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).fill()
            NSColor.systemPink.setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3))
            ring.lineWidth = 3
            ring.stroke()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 11, dy: 11)).fill()
        }
    }

    panel.contentView = CursorView(frame: CGRect(origin: .zero, size: CGSize(width: size, height: size)))
    panel.orderFrontRegardless()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: duration))
    panel.orderOut(nil)
}

func postAccessibilityClick(_ config: Config, showCursor: Bool = true) throws {
    guard let pid = config.pid else {
        throw ToolError.usage("axclick requires --pid\n\n\(usage())")
    }
    let point = try requirePoint(config)
    if showCursor && !config.noCursor && !config.dryRun {
        showCursorMarker(at: point, duration: config.cursorDuration)
    }

    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    guard AXIsProcessTrustedWithOptions(options) else {
        throw ToolError.runtime("Accessibility permission is required for axclick")
    }

    let app = AXUIElementCreateApplication(pid)
    var hitElement: AXUIElement?
    let error = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hitElement)
    guard error == .success, let element = hitElement else {
        throw ToolError.runtime("No AX element for pid \(pid) at \(point); AX error \(error.rawValue)")
    }

    let target = deepestPressableElement(element, at: point) ?? element
    if config.dryRun {
        print("dry-run axclick pid=\(pid) point=\(point) hit={\(axElementSummary(element))} target={\(axElementSummary(target))}")
        return
    }

    let pressError = AXUIElementPerformAction(target, kAXPressAction as CFString)
    guard pressError == .success else {
        throw ToolError.runtime("AXPress failed for pid \(pid) at \(point); target={\(axElementSummary(target))} AX error \(pressError.rawValue)")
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

func resolveWindowLocalAppKitPoint(config: Config, screenPoint: CGPoint) throws -> CGPoint {
    if let localX = config.localX, let localY = config.localY {
        return CGPoint(x: localX, y: localY)
    }

    guard let windowID = config.windowID else {
        throw ToolError.usage("bgclick requires --window\n\n\(usage())")
    }

    let bounds = try windowBounds(windowID: windowID)
    return CGPoint(
        x: screenPoint.x - bounds.origin.x,
        y: bounds.maxY - screenPoint.y
    )
}

func postDirectClick(_ config: Config) throws {
    let point = try requirePoint(config)
    let button = try mouseButton(config.button)
    let types = eventTypes(for: button)
    let source = CGEventSource(stateID: .hidSystemState)

    if config.dryRun {
        print("dry-run direct click point=\(point) button=\(config.button) count=\(config.count) pressDuration=\(config.pressDuration) warp=\(!config.noWarp)")
        return
    }

    for clickIndex in 1...config.count {
        if !config.noWarp {
            CGWarpMouseCursorPosition(point)
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            Thread.sleep(forTimeInterval: 0.01)
        }

        guard let down = CGEvent(mouseEventSource: source, mouseType: types.down, mouseCursorPosition: point, mouseButton: button),
              let up = CGEvent(mouseEventSource: source, mouseType: types.up, mouseCursorPosition: point, mouseButton: button) else {
            throw ToolError.runtime("Failed to create CGEvent")
        }

        down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
        up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
        down.post(tap: .cghidEventTap)
        if config.pressDuration > 0 {
            Thread.sleep(forTimeInterval: config.pressDuration)
        }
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
    let appKitLocalPoint = try resolveWindowLocalAppKitPoint(config: config, screenPoint: screenPoint)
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
        location: appKitLocalPoint,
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
        print("dry-run bgclick pid=\(pid) window=\(config.windowID ?? 0) point=\(point) local=\(local) button=\(config.button) count=\(config.count) pressDuration=\(config.pressDuration)")
        return
    }

    if !config.noCursor {
        showCursorMarker(at: point, duration: config.cursorDuration)
    }

    for clickIndex in 1...config.count {
        let down = try makeBackgroundEvent(config: eventConfig, type: types.down, clickState: clickIndex)
        let up = try makeBackgroundEvent(config: eventConfig, type: types.up, clickState: clickIndex)
        down.postToPid(pid)
        if config.pressDuration > 0 {
            Thread.sleep(forTimeInterval: config.pressDuration)
        }
        up.postToPid(pid)

        if clickIndex < config.count {
            Thread.sleep(forTimeInterval: config.interval)
        }
    }
}

func postSmartClick(_ config: Config) throws {
    let point = try requirePoint(config)
    if config.dryRun {
        try postAccessibilityClick(config, showCursor: false)
        try postBackgroundClick(config)
        return
    }

    if !config.noCursor {
        showCursorMarker(at: point, duration: config.cursorDuration)
    }

    do {
        try postAccessibilityClick(config, showCursor: false)
    } catch {
        try postBackgroundClick(config)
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
    case "windowshot":
        try captureWindowShot(config)
    case "click":
        try postDirectClick(config)
    case "bgclick":
        try postBackgroundClick(config)
    case "axclick":
        try postAccessibilityClick(config)
    case "smartclick":
        try postSmartClick(config)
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
