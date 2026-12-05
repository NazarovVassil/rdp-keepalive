// rdp-keepalive
//
// Keeps a Remote Desktop session from timing out by clicking the Windows Start
// button: one left click opens the Start menu, a second click a second later
// closes it again.
//
// The click point is given relative to the top-left corner of the *session*
// (the remote desktop area), not the client window, so window chrome above the
// desktop is accounted for.
//
// Build:  ./build.sh
//
// Modes:
//   pair  (default) click, wait --gap seconds, click again
//   click           a single click
//   move            jiggle the pointer inside the session without clicking
//   key             briefly activate the client and press Shift

import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

// MARK: - Globals

nonisolated(unsafe) var gStop = false
nonisolated(unsafe) var gSignalSources: [DispatchSourceSignal] = []

func warn(_ message: String) {
    FileHandle.standardError.write("rdp-keepalive: \(message)\n".data(using: .utf8)!)
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    warn(message)
    exit(code)
}

func rectText(_ r: CGRect) -> String {
    String(format: "%.0f,%.0f %.0fx%.0f", r.minX, r.minY, r.width, r.height)
}

func pointText(_ p: CGPoint) -> String {
    String(format: "%.0f,%.0f", p.x, p.y)
}

// MARK: - Configuration

struct Config {
    var intervalMin: Double = 300
    var intervalMax: Double = 600
    var criticalMax: Double = 840      // hard ceiling for one cycle
    var gap: Double = 1.0
    var clicks: Int = 2
    var mode: String = "pair"
    var at: CGPoint = CGPoint(x: 27, y: 38)          // full-screen offset
    var atWindowed: CGPoint = CGPoint(x: 32, y: 32)  // windowed offset
    var absolutePoint: CGPoint? = nil
    var scale: Double = 1.0
    var titleBar: Double = 28                    // fallback chrome height
    var windowFilter: String? = nil
    var sessionFilter: String? = nil
    var pidFilter: pid_t? = nil
    var sessionsReport = false
    var button: CGMouseButton = .left
    var once = false
    var duration: Double = 0
    var idleWait: Double = 5          // seconds of mouse quiet before clicking
    var idleTimeout: Double? = nil    // default: --interval-max
    var list = false
    var capture = false
    var probe = false
    var service = false
    var requestPermission = false
    var force = false
    var keyCode: CGKeyCode = 56
    var restoreFocus = true
}

let helpText = """
rdp-keepalive — keeps an RDP session alive by clicking the Start button

USAGE
  rdp-keepalive [options]

  Every cycle first looks for an active Remote Desktop session window. If there
  is none, it logs why and sleeps until the next random interval.

TARGETING
  --at <x,y>             Click point when the session is full screen.
                         Default: 27,38
  --at-windowed <x,y>    Click point when the client runs in a window (the
                         desktop is offset by the client chrome and may be
                         scaled). Default: 32,32
  --point <x,y>          Absolute screen coordinate; overrides --at.
  --scale <factor>       Multiply --at by this if the session is scaled.
                         Default: 1
  --titlebar <points>    Height of client chrome above the desktop, used when
                         the content area cannot be detected. Default: 28
  --window <substring>   Match a different client window (owner name or title).
  --session-window <s>   Only count windows whose title contains this as a
                         session. Use when the client's connection manager is
                         not recognised automatically.
  --pid <pid>            Restrict to one process id.

ACTION
  --mode <mode>          pair | click | move | key. Default: pair
                           pair  — click, wait, click again (opens/closes Start)
                           click — one click per interval
                           move  — jiggle the pointer, never clicks
                           key   — activate client, press Shift, restore focus
  --gap <seconds>        Delay between the two clicks. Default: 1.0
  --clicks <n>           Clicks per cycle for --mode pair. Default: 2
  --button <b>           left | right | middle. Default: left
  --restore-focus        (default) put the pointer back and give focus back to
                         the app that had it before the click or key press
  --no-restore-focus     Leave the pointer and focus where the click left them
  --restore <yes|no>     Same as the two options above, in one argument
  --key <code>           Virtual key code for --mode key. Default: 56 (Shift)

TIMING
  --interval-min <t>     Shortest wait between cycles. Default: 5m
  --interval-max <t>     Longest wait between cycles. Default: 10m
                         A fresh random wait in this range is chosen for every
                         cycle. Times accept 45, 45s, 5m, 1h.
  --interval <t>         Fixed wait, overrides the range.
  --critical-max <t>     Hard ceiling for one cycle: while you keep typing or
                         moving, the click waits no longer than this, measured
                         from the start of the cycle. Default: 14m
  --duration <t>         Stop after this long. Default: run until stopped
  --once                 Run a single cycle, then exit
  --service              Run until stopped; if Accessibility permission is not
                         granted yet, wait for it instead of exiting
  --idle <t>             Wait until the mouse and keyboard have been still this
                         long before clicking. 0 disables the wait. Default: 5s
  --idle-timeout <t>     Lower the ceiling for a cycle: click anyway once this
                         long has passed. Default: the ceiling itself

DIAGNOSTICS
  --sessions             Show how the client's windows are classified
                         (session / connection manager) and exit
  --list                 List visible windows and exit
  --capture              Print the pointer position, the detected session
                         origin, and the offset between them, then exit.
                         Hover the Start button, run this, and you will see the
                         true offset to use with --at.
  --request-permission   Show macOS's Accessibility prompt (which registers
                         this binary in the list) and exit
  --probe                Move the pointer to the computed target and exit
                         without clicking, so you can check where it lands.
  --force                Skip the Accessibility permission check
  --help                 Show this text
  --version              Show version

PERMISSIONS
  Posting synthetic input requires Accessibility permission:
    System Settings › Privacy & Security › Accessibility
  Grant it to the terminal app when running by hand, and to the rdp-keepalive
  binary itself when running under launchd.

EXIT CODES
  0 done/dry run ok   2 permission missing   3 no matching window
  4 skipped (target covered)                 1 usage error
"""

// MARK: - Window discovery

struct WindowInfo {
    let id: CGWindowID
    let pid: pid_t
    let owner: String
    let title: String
    let bounds: CGRect
}

let rdpBundleIDs: Set<String> = ["com.microsoft.rdc.macos", "com.microsoft.rdc.mac"]
let rdpOwnerHints = ["windows app", "microsoft remote desktop", "rd client"]
let minimumWidth = 250.0
let minimumHeight = 180.0

func visibleWindows() -> [WindowInfo] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
        return []
    }

    var result: [WindowInfo] = []
    for entry in raw {
        let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        if layer != 0 { continue }

        let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
        if alpha <= 0 { continue }

        guard
            let rawBounds = entry[kCGWindowBounds as String] as? [String: Any],
            let x = (rawBounds["X"] as? NSNumber)?.doubleValue,
            let y = (rawBounds["Y"] as? NSNumber)?.doubleValue,
            let w = (rawBounds["Width"] as? NSNumber)?.doubleValue,
            let h = (rawBounds["Height"] as? NSNumber)?.doubleValue,
            w > 1, h > 1
        else { continue }

        let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
        let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
        let owner = (entry[kCGWindowOwnerName as String] as? String) ?? ""
        let title = (entry[kCGWindowName as String] as? String) ?? ""

        result.append(WindowInfo(id: id, pid: pid, owner: owner, title: title,
                                 bounds: CGRect(x: x, y: y, width: w, height: h)))
    }
    return result
}

func isRDPWindow(_ window: WindowInfo) -> Bool {
    let owner = window.owner.lowercased()
    if rdpOwnerHints.contains(where: { owner.contains($0) }) { return true }
    if let app = NSRunningApplication(processIdentifier: window.pid),
       let bundleID = app.bundleIdentifier,
       rdpBundleIDs.contains(bundleID) {
        return true
    }
    return false
}

func matchesFilter(_ window: WindowInfo, _ cfg: Config) -> Bool {
    if let pid = cfg.pidFilter, window.pid != pid { return false }

    guard let filter = cfg.windowFilter else { return isRDPWindow(window) }

    let needle = filter.lowercased()
    if window.owner.lowercased().contains(needle) { return true }
    if !window.title.isEmpty, window.title.lowercased().contains(needle) { return true }
    return false
}

// MARK: - Session detection

/// Titles the client uses for its connection manager, i.e. the window listing
/// remote PCs. That window is not a session and must never be clicked.
let managerTitles: Set<String> = [
    "windows app",
    "microsoft remote desktop",
    "remote desktop",
    "connection center",
]

enum WindowRole: String {
    case session
    case manager = "connection manager"
    case ignored
}

struct Candidate {
    let index: Int
    let window: WindowInfo
    let title: String
    let role: WindowRole
}

struct SessionScan {
    let candidates: [Candidate]
    let appRunning: Bool
    let axAvailable: Bool
    let windows: [WindowInfo]

    var sessions: [Candidate] { candidates.filter { $0.role == .session } }
    var managers: [Candidate] { candidates.filter { $0.role == .manager } }
    var ignored: [Candidate] { candidates.filter { $0.role == .ignored } }
}

func normalizedTitle(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}

/// Window titles from the Accessibility API, which — unlike CGWindowList —
/// does not need Screen Recording permission.
func accessibilityWindowTitles(pid: pid_t) -> [(bounds: CGRect, title: String)] {
    guard AXIsProcessTrusted() else { return [] }
    let app = AXUIElementCreateApplication(pid)
    guard let windows = axValue(app, kAXWindowsAttribute as String) as? [AXUIElement] else {
        return []
    }
    return windows.compactMap { element in
        guard let bounds = axFrame(element) else { return nil }
        let title = (axValue(element, kAXTitleAttribute as String) as? String) ?? ""
        return (bounds, title)
    }
}

func titleFor(_ window: WindowInfo, _ titles: [(bounds: CGRect, title: String)]) -> String {
    for entry in titles where
        abs(entry.bounds.minX - window.bounds.minX) < 3 &&
        abs(entry.bounds.minY - window.bounds.minY) < 3 &&
        abs(entry.bounds.width - window.bounds.width) < 3 &&
        abs(entry.bounds.height - window.bounds.height) < 3 {
        return entry.title
    }
    return window.title
}

func remoteDesktopAppRunning() -> Bool {
    for bundleID in rdpBundleIDs where
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
        return true
    }
    return false
}

func roleFor(_ window: WindowInfo, title: String, _ cfg: Config) -> WindowRole {
    if let include = cfg.sessionFilter {
        let needle = include.lowercased()
        let hit = title.lowercased().contains(needle) || window.owner.lowercased().contains(needle)
        return hit ? .session : .ignored
    }
    // An explicit --window target is taken at face value.
    if cfg.windowFilter != nil { return .session }
    if managerTitles.contains(normalizedTitle(title)) { return .manager }
    return .session
}

func scanSessions(_ cfg: Config) -> SessionScan {
    let windows = visibleWindows()
    let axAvailable = AXIsProcessTrusted()

    let matching = windows.enumerated().filter { _, window in
        guard matchesFilter(window, cfg) else { return false }
        return window.bounds.width >= minimumWidth && window.bounds.height >= minimumHeight
    }

    var titleCache: [pid_t: [(bounds: CGRect, title: String)]] = [:]
    var candidates: [Candidate] = []

    for (index, window) in matching {
        var title = window.title
        if axAvailable {
            if titleCache[window.pid] == nil {
                titleCache[window.pid] = accessibilityWindowTitles(pid: window.pid)
            }
            title = titleFor(window, titleCache[window.pid] ?? [])
        }
        candidates.append(Candidate(index: index, window: window, title: title,
                                    role: roleFor(window, title: title, cfg)))
    }

    let appRunning = cfg.windowFilter != nil
        ? !candidates.isEmpty
        : remoteDesktopAppRunning()

    return SessionScan(candidates: candidates, appRunning: appRunning,
                       axAvailable: axAvailable, windows: windows)
}

/// The first window in front-to-back order that covers `point` and sits above
/// `index`.
func occluder(at point: CGPoint, in windows: [WindowInfo], above index: Int) -> WindowInfo? {
    guard index > 0 else { return nil }
    for i in 0..<index {
        if windows[i].bounds.contains(point) { return windows[i] }
    }
    return nil
}

// MARK: - Session content area

struct SessionRect {
    let content: CGRect
    let fullScreen: Bool
    let source: String
}

func axValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let positionRef = axValue(element, kAXPositionAttribute as String),
          let sizeRef = axValue(element, kAXSizeAttribute as String),
          CFGetTypeID(positionRef) == AXValueGetTypeID(),
          CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }

    var position = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionRef as! AXValue, .cgPoint, &position),
          AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: position, size: size)
}

/// Largest descendant that covers most of the window and starts below its top
/// edge — that is the remote desktop view, without the client chrome.
func findContentArea(_ element: AXUIElement, inside window: CGRect, depth: Int) -> CGRect? {
    guard depth <= 4,
          let children = axValue(element, kAXChildrenAttribute as String) as? [AXUIElement] else {
        return nil
    }

    var best: CGRect?
    for child in children {
        guard let frame = axFrame(child) else { continue }
        let bigEnough = frame.width > window.width * 0.5 && frame.height > window.height * 0.5
        let belowTopEdge = frame.minY >= window.minY + 1
        if bigEnough && belowTopEdge {
            if let current = best {
                if frame.width * frame.height > current.width * current.height { best = frame }
            } else {
                best = frame
            }
        }
        if let deeper = findContentArea(child, inside: window, depth: depth + 1) {
            if let current = best {
                if deeper.width * deeper.height > current.width * current.height { best = deeper }
            } else {
                best = deeper
            }
        }
    }
    return best
}

func accessibilityContent(pid: pid_t, windowBounds: CGRect) -> (rect: CGRect, fullScreen: Bool)? {
    guard AXIsProcessTrusted() else { return nil }

    let app = AXUIElementCreateApplication(pid)
    guard let windows = axValue(app, kAXWindowsAttribute as String) as? [AXUIElement] else {
        return nil
    }

    for window in windows {
        guard let frame = axFrame(window) else { continue }
        if abs(frame.width - windowBounds.width) < 3, abs(frame.height - windowBounds.height) < 3 {
            let fullScreen = (axValue(window, "AXFullScreen") as? NSNumber)?.boolValue ?? false
            if fullScreen { return (frame, true) }
            if let content = findContentArea(window, inside: frame, depth: 0) {
                return (content, false)
            }
            return nil
        }
    }
    return nil
}

/// True when the window covers a whole display, which means there is no client
/// chrome above the remote desktop.
func isFullScreen(_ window: WindowInfo) -> Bool {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    for screen in NSScreen.screens {
        guard let number = screen.deviceDescription[key] as? NSNumber else { continue }
        let displayBounds = CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        if abs(window.bounds.minX - displayBounds.minX) < 2,
           abs(window.bounds.minY - displayBounds.minY) < 2,
           abs(window.bounds.width - displayBounds.width) < 2,
           abs(window.bounds.height - displayBounds.height) < 2 {
            return true
        }
    }
    return false
}

func resolveSession(_ cfg: Config, _ window: WindowInfo) -> SessionRect {
    let geometryFullScreen = isFullScreen(window)

    if let detected = accessibilityContent(pid: window.pid, windowBounds: window.bounds) {
        let fullScreen = detected.fullScreen || geometryFullScreen
        return SessionRect(content: fullScreen ? window.bounds : detected.rect,
                           fullScreen: fullScreen,
                           source: fullScreen ? "full-screen session, no chrome"
                                              : "detected content area")
    }

    if geometryFullScreen {
        return SessionRect(content: window.bounds, fullScreen: true,
                           source: "full-screen session, no chrome")
    }

    let inset = max(0, cfg.titleBar)
    let content = CGRect(x: window.bounds.minX,
                         y: window.bounds.minY + inset,
                         width: window.bounds.width,
                         height: max(1, window.bounds.height - inset))
    return SessionRect(content: content, fullScreen: false,
                       source: "window frame minus \(Int(inset))pt chrome")
}

func targetPoint(_ cfg: Config, _ session: SessionRect) -> CGPoint {
    if let fixed = cfg.absolutePoint {
        return CGPoint(x: fixed.x, y: fixed.y)
    }
    let offset = session.fullScreen ? cfg.at : cfg.atWindowed
    return CGPoint(x: session.content.minX + offset.x * cfg.scale,
                   y: session.content.minY + offset.y * cfg.scale)
}

// MARK: - Input generation

func postMouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, clickState: Int64 = 0) {
    guard let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                              mouseType: type,
                              mouseCursorPosition: point,
                              mouseButton: button) else { return }
    if clickState > 0 {
        event.setIntegerValueField(.mouseEventClickState, value: clickState)
    }
    event.post(tap: .cghidEventTap)
}

func postKey(pid: pid_t, code: CGKeyCode, down: Bool) {
    guard let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState),
                              virtualKey: code,
                              keyDown: down) else { return }
    event.postToPid(pid)
}

func currentPointer() -> CGPoint {
    CGEvent(source: nil)?.location ?? .zero
}

func movePointer(to point: CGPoint) {
    postMouse(.mouseMoved, at: point, button: .left)
}

/// Click, wait, click — opens and then closes the Start menu. The pointer and,
/// when configured, the previously frontmost app are restored afterwards.
func performClickSeries(_ cfg: Config, at point: CGPoint) {
    let saved = currentPointer()
    let previousApp = NSWorkspace.shared.frontmostApplication

    movePointer(to: point)
    usleep(80_000)

    for index in 0..<max(1, cfg.clicks) {
        if index > 0 {
            usleep(useconds_t(max(0.05, cfg.gap) * 1_000_000))
        }
        let down: CGEventType = cfg.button == .right ? .rightMouseDown
            : (cfg.button == .center ? .otherMouseDown : .leftMouseDown)
        let up: CGEventType = cfg.button == .right ? .rightMouseUp
            : (cfg.button == .center ? .otherMouseUp : .leftMouseUp)

        postMouse(down, at: point, button: cfg.button, clickState: 1)
        usleep(40_000)
        postMouse(up, at: point, button: cfg.button, clickState: 1)
    }

    usleep(80_000)
    if cfg.restoreFocus {
        movePointer(to: saved)
    }

    // A click activates the client window. Give focus back to whatever had it,
    // unless the click landed in the app that already had it.
    if cfg.restoreFocus, let previousApp {
        usleep(150_000)
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != previousApp.processIdentifier {
            activate(previousApp)
        }
    }
}

func performJiggle(at point: CGPoint) {
    let saved = currentPointer()
    movePointer(to: point)
    usleep(40_000)
    movePointer(to: CGPoint(x: point.x + 1, y: point.y))
    usleep(40_000)
    movePointer(to: saved)
}

func activate(_ app: NSRunningApplication) {
    if #available(macOS 14.0, *) {
        _ = app.activate()
    } else {
        _ = app.activate(options: [.activateIgnoringOtherApps])
    }
}

func performKey(pid: pid_t, code: CGKeyCode, restoreFocus: Bool) {
    let previous = NSWorkspace.shared.frontmostApplication
    if let app = NSRunningApplication(processIdentifier: pid) {
        activate(app)
        usleep(200_000)
    }

    postKey(pid: pid, code: code, down: true)
    usleep(40_000)
    postKey(pid: pid, code: code, down: false)

    if restoreFocus, let previous, previous.processIdentifier != pid {
        usleep(150_000)
        activate(previous)
    }
}

/// Seconds since the most recent mouse *or keyboard* event, in this session.
/// Keys count so a click never lands in the middle of typing.
func inputIdleSeconds() -> Double {
    let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp,
                                .rightMouseDown, .rightMouseUp,
                                .otherMouseDown, .otherMouseUp,
                                .scrollWheel,
                                .keyDown, .keyUp, .flagsChanged]
    return types
        .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
        .min() ?? 0
}

/// Blocks until there has been no mouse or keyboard input for `required`
/// seconds, or until `hardDeadline` passes. The deadline is what stops a long
/// typing session from postponing the click indefinitely; it is measured from
/// the start of the cycle, so a click cannot arrive later than `--critical-max`
/// after the cycle began. Returns true if input went quiet.
func waitForInputIdle(required: Double, hardDeadline: Date) -> Bool {
    guard required > 0 else { return true }
    while !gStop {
        if inputIdleSeconds() >= required { return true }
        if Date() >= hardDeadline { return false }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return false
}

// MARK: - Permissions

func accessibilityGranted() -> Bool { AXIsProcessTrusted() }

/// Shows the system's "wants to control this computer" alert, which also
/// registers the binary in the Accessibility list so it can be toggled on.
@discardableResult
func requestAccessibilityPrompt() -> Bool {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
}

func explainPermissionProblem() {
    warn("macOS Accessibility permission is missing, so synthetic input is ignored.")
    warn("Grant it in System Settings › Privacy & Security › Accessibility to:")
    warn("  • the terminal app, when running rdp-keepalive by hand;")
    warn("  • the rdp-keepalive binary itself, when running under launchd.")
    warn("Then run: open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'")
}

// MARK: - Diagnostics

func pad(_ text: String, _ width: Int) -> String {
    if text.count >= width { return text }
    return text + String(repeating: " ", count: width - text.count)
}

func printWindows() {
    let windows = visibleWindows()
    print(pad("PID", 7) + pad("OWNER", 25) + pad("BOUNDS", 22) + "TITLE")
    for window in windows {
        let marker = isRDPWindow(window) ? "*" : " "
        let title = window.title.isEmpty ? "(needs Screen Recording to read)" : window.title
        print(pad(String(window.pid), 7) + marker + pad(window.owner, 23)
              + pad(rectText(window.bounds), 22) + title)
    }
    print("\n* = recognised Remote Desktop client window")
}

func printSessions(_ cfg: Config) {
    let scan = scanSessions(cfg)

    print("accessibility  \(scan.axAvailable ? "granted" : "NOT granted (clicking needs it; titles used when available)")")
    print("client         \(scan.appRunning ? "running" : "not running")")
    print("")
    print(pad("PID", 7) + pad("ROLE", 22) + pad("BOUNDS", 22) + "TITLE")
    for candidate in scan.candidates {
        let title = candidate.title.isEmpty ? "(no title)" : candidate.title
        print(pad(String(candidate.window.pid), 7) + pad(candidate.role.rawValue, 22)
              + pad(rectText(candidate.window.bounds), 22) + title)
    }
    if scan.candidates.isEmpty {
        print("(no Remote Desktop windows found)")
    }
    print("")
    print("sessions \(scan.sessions.count) · connection managers \(scan.managers.count) · ignored \(scan.ignored.count)")
    if scan.sessions.isEmpty {
        print("→ the service would sleep through the next interval")
    }
}

func describe(_ cfg: Config, _ candidate: Candidate, _ session: SessionRect) -> CGPoint {
    let point = targetPoint(cfg, session)
    print("window      \(candidate.window.owner)  pid \(candidate.window.pid)  \(rectText(candidate.window.bounds))")
    print("title       \(candidate.title.isEmpty ? "(none)" : candidate.title)")
    print("session     \(rectText(session.content))  [\(session.source)]")
    if let fixed = cfg.absolutePoint {
        print("target      absolute \(pointText(fixed))")
    } else {
        let offset = session.fullScreen ? cfg.at : cfg.atWindowed
        let mode = session.fullScreen ? "full screen" : "windowed"
        print("offset      \(pointText(offset)) (\(mode))  scale \(cfg.scale)")
    }
    print("screen pt   \(pointText(point))")
    return point
}

func candidateForDiagnostics(_ cfg: Config) -> Candidate? {
    let scan = scanSessions(cfg)
    return scan.sessions.first ?? scan.candidates.first
}

func runCapture(_ cfg: Config) {
    let pointer = currentPointer()
    print("pointer     \(pointText(pointer))")

    guard let candidate = candidateForDiagnostics(cfg) else {
        warn("no Remote Desktop window found (try --sessions).")
        exit(3)
    }
    let session = resolveSession(cfg, candidate.window)
    _ = describe(cfg, candidate, session)

    let offsetX = pointer.x - session.content.minX
    let offsetY = pointer.y - session.content.minY
    print("offset now  \(pointText(CGPoint(x: offsetX, y: offsetY)))")
    print("\nHover the Start button and run --capture again to measure the offset to use with --at.")
}

func runProbe(_ cfg: Config) {
    guard let candidate = candidateForDiagnostics(cfg) else {
        warn("no Remote Desktop window found (try --sessions).")
        exit(3)
    }
    let session = resolveSession(cfg, candidate.window)
    let point = describe(cfg, candidate, session)

    if !session.content.contains(point) {
        warn("target is outside the detected session area — check --at, --scale or --titlebar.")
    }

    movePointer(to: point)
    usleep(100_000)

    // Verify that the event actually went through: without Accessibility
    // permission the post is accepted but silently dropped.
    let landed = currentPointer()
    if abs(landed.x - point.x) < 2, abs(landed.y - point.y) < 2 {
        print("\npointer moved to \(pointText(point)); no click was sent.")
    } else {
        print("\npointer did NOT move (still at \(pointText(landed))).")
        print("Synthetic input needs Accessibility permission for this process;")
        print("use --capture instead, which only reads the pointer.")
    }
}

// MARK: - One cycle

func performOnce(_ cfg: Config, cycleStart: Date) -> Int32 {
    var scan = scanSessions(cfg)
    guard scan.sessions.first != nil else { return 3 }

    // Never yank the pointer out of someone's hand: click only once the mouse
    // and keyboard have been still for a moment. The cycle has a hard ceiling
    // so a long typing session cannot postpone it forever.
    if cfg.idleWait > 0 {
        let ceiling = min(cfg.criticalMax, cfg.idleTimeout ?? cfg.criticalMax)
        _ = waitForInputIdle(required: cfg.idleWait,
                             hardDeadline: cycleStart.addingTimeInterval(ceiling))
    }
    if gStop { return 3 }

    // The window may have moved or closed while waiting.
    scan = scanSessions(cfg)
    guard let candidate = scan.sessions.first else { return 3 }

    if cfg.mode == "key" {
        performKey(pid: candidate.window.pid, code: cfg.keyCode, restoreFocus: cfg.restoreFocus)
        return 0
    }

    let session = resolveSession(cfg, candidate.window)
    let point = targetPoint(cfg, session)

    if occluder(at: point, in: scan.windows, above: candidate.index) != nil {
        return 4
    }

    switch cfg.mode {
    case "pair", "click":
        performClickSeries(cfg, at: point)
    case "move":
        performJiggle(at: point)
    default:
        fail("unknown --mode '\(cfg.mode)' (use pair, click, move or key)", code: 1)
    }

    return 0
}

// MARK: - Arguments

func parsePoint(_ value: String) -> CGPoint? {
    let parts = value.split(separator: ",")
    guard parts.count == 2,
          let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
          let y = Double(parts[1].trimmingCharacters(in: .whitespaces)) else { return nil }
    return CGPoint(x: x, y: y)
}

/// Accepts "45", "45s", "5m", "1h".
func parseSeconds(_ raw: String) -> Double? {
    let text = raw.trimmingCharacters(in: .whitespaces).lowercased()
    guard !text.isEmpty else { return nil }
    let multipliers: [Character: Double] = ["s": 1, "m": 60, "h": 3600]
    if let suffix = text.last, let multiplier = multipliers[suffix] {
        guard let value = Double(text.dropLast()) else { return nil }
        return value * multiplier
    }
    return Double(text)
}

func parseArguments(_ args: [String]) -> Config {
    var cfg = Config()
    var index = 0

    func nextValue(_ name: String) -> String {
        index += 1
        guard index < args.count else { fail("\(name) needs a value", code: 1) }
        return args[index]
    }

    while index < args.count {
        let arg = args[index]
        switch arg {
        case "--help", "-h":
            print(helpText)
            exit(0)
        case "--version":
            print("rdp-keepalive 1.8.3")
            exit(0)
        case "--interval":
            guard let value = parseSeconds(nextValue(arg)), value >= 1 else {
                fail("--interval must be a duration of at least 1 second (45, 5m, 1h)")
            }
            cfg.intervalMin = value
            cfg.intervalMax = value
        case "--interval-min":
            guard let value = parseSeconds(nextValue(arg)), value >= 1 else {
                fail("--interval-min must be a duration of at least 1 second (45, 5m, 1h)")
            }
            cfg.intervalMin = value
        case "--interval-max":
            guard let value = parseSeconds(nextValue(arg)), value >= 1 else {
                fail("--interval-max must be a duration of at least 1 second (45, 5m, 1h)")
            }
            cfg.intervalMax = value
        case "--critical-max":
            guard let value = parseSeconds(nextValue(arg)), value >= 1 else {
                fail("--critical-max must be a duration of at least 1 second (45, 5m, 1h)")
            }
            cfg.criticalMax = value
        case "--gap":
            guard let value = parseSeconds(nextValue(arg)), value >= 0 else {
                fail("--gap must be a duration of at least 0 (1, 1.5, 2s)")
            }
            cfg.gap = value
        case "--clicks":
            guard let value = Int(nextValue(arg)), value >= 1 else {
                fail("--clicks must be an integer >= 1")
            }
            cfg.clicks = value
        case "--mode":
            let value = nextValue(arg).lowercased()
            guard ["pair", "click", "move", "key"].contains(value) else {
                fail("--mode must be pair, click, move or key")
            }
            cfg.mode = value
        case "--at":
            guard let point = parsePoint(nextValue(arg)) else {
                fail("--at must look like x,y (e.g. 27,38)")
            }
            cfg.at = point
        case "--at-windowed":
            guard let point = parsePoint(nextValue(arg)) else {
                fail("--at-windowed must look like x,y (e.g. 32,32)")
            }
            cfg.atWindowed = point
        case "--point":
            guard let point = parsePoint(nextValue(arg)) else {
                fail("--point must look like x,y (e.g. 200,300)")
            }
            cfg.absolutePoint = point
        case "--scale":
            guard let value = Double(nextValue(arg)), value > 0 else {
                fail("--scale must be a positive number")
            }
            cfg.scale = value
        case "--titlebar":
            guard let value = Double(nextValue(arg)), value >= 0 else {
                fail("--titlebar must be a non-negative number of points")
            }
            cfg.titleBar = value
        case "--button":
            switch nextValue(arg).lowercased() {
            case "left": cfg.button = .left
            case "right": cfg.button = .right
            case "middle": cfg.button = .center
            default: fail("--button must be left, right or middle")
            }
        case "--key":
            guard let code = CGKeyCode(nextValue(arg)) else {
                fail("--key must be a virtual key code, e.g. 56 (Shift)")
            }
            cfg.keyCode = code
        case "--window":
            cfg.windowFilter = nextValue(arg)
        case "--session-window":
            cfg.sessionFilter = nextValue(arg)
        case "--pid":
            guard let pid = Int32(nextValue(arg)), pid > 0 else {
                fail("--pid must be a positive process id")
            }
            cfg.pidFilter = pid
        case "--duration":
            guard let value = parseSeconds(nextValue(arg)), value > 0 else {
                fail("--duration must be a duration greater than 0 (10m, 1h)")
            }
            cfg.duration = value
        case "--idle":
            guard let value = parseSeconds(nextValue(arg)), value >= 0 else {
                fail("--idle must be a duration of at least 0 (5, 5s, 1m)")
            }
            cfg.idleWait = value
        case "--idle-timeout":
            guard let value = parseSeconds(nextValue(arg)), value > 0 else {
                fail("--idle-timeout must be a duration greater than 0 (10m)")
            }
            cfg.idleTimeout = value
        case "--once": cfg.once = true
        case "--service": cfg.service = true
        case "--list": cfg.list = true
        case "--sessions": cfg.sessionsReport = true
        case "--request-permission": cfg.requestPermission = true
        case "--capture": cfg.capture = true
        case "--probe": cfg.probe = true
        case "--force": cfg.force = true
        case "--restore-focus": cfg.restoreFocus = true
        case "--no-restore-focus": cfg.restoreFocus = false
        case "--restore":
            switch nextValue(arg).lowercased() {
            case "1", "yes", "true", "on": cfg.restoreFocus = true
            case "0", "no", "false", "off": cfg.restoreFocus = false
            default: fail("--restore expects yes or no")
            }
        default:
            fail("unknown option '\(arg)' — see --help")
        }
        index += 1
    }

    if cfg.intervalMax < cfg.intervalMin {
        fail("--interval-max must be greater than or equal to --interval-min")
    }
    if cfg.criticalMax < cfg.intervalMax {
        cfg.criticalMax = cfg.intervalMax
        warn("--critical-max raised to --interval-max")
    }
    return cfg
}

// MARK: - Signals

func installSignalHandlers() {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler { gStop = true }
        source.resume()
        gSignalSources.append(source)
    }
}

// MARK: - Scheduling

/// Uniform wait in [min, max], re-drawn for every cycle.
func nextInterval(_ cfg: Config) -> Double {
    guard cfg.intervalMax > cfg.intervalMin else { return cfg.intervalMin }
    return Double.random(in: cfg.intervalMin...cfg.intervalMax)
}

/// Sleeps for `seconds`, waking early on a signal or when the deadline passes.
/// Returns false when the run should end.
func waitFor(_ seconds: Double, deadline: Date?) -> Bool {
    let until = Date().addingTimeInterval(seconds)
    while !gStop {
        if let deadline, Date() >= deadline { return false }
        if Date() >= until { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return false
}

// MARK: - Entry point

func run() {
    let cfg = parseArguments(Array(CommandLine.arguments.dropFirst()))

    if cfg.list {
        printWindows()
        exit(0)
    }

    if cfg.sessionsReport {
        printSessions(cfg)
        exit(0)
    }

    if cfg.requestPermission {
        let trusted = requestAccessibilityPrompt()
        print(trusted ? "accessibility: already granted"
                      : "accessibility: prompt shown — toggle the entry in System Settings")
        exit(trusted ? 0 : 2)
    }

    if cfg.capture {
        runCapture(cfg)
        exit(0)
    }

    if cfg.probe {
        runProbe(cfg)
        exit(0)
    }

    installSignalHandlers()

    if !cfg.force && !accessibilityGranted() {
        guard cfg.service else {
            if isatty(STDERR_FILENO) != 0 {
                explainPermissionProblem()
            }
            exit(2)
        }
        // Ask macOS to register us in the Accessibility list, then wait. This
        // is the one place a prompt can be addressed to this binary rather
        // than to the terminal that launched it.
        _ = requestAccessibilityPrompt()

        // Started by launchd before the user granted permission: wait quietly
        // rather than exiting, which would make KeepAlive restart in a loop.
        while !gStop && !accessibilityGranted() {
            Thread.sleep(forTimeInterval: 5)
        }
        if gStop { exit(0) }
    }

    if cfg.once {
        exit(performOnce(cfg, cycleStart: Date()))
    }

    let deadline = cfg.duration > 0 ? Date().addingTimeInterval(cfg.duration) : nil

    // Check first: if a session is up, act now; if not, skip and wait.
    while !gStop {
        _ = performOnce(cfg, cycleStart: Date())
        if let deadline, Date() >= deadline { break }

        guard waitFor(nextInterval(cfg), deadline: deadline) else { break }
    }

    exit(0)
}

run()
