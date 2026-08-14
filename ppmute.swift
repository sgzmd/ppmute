// ppmute.swift
// ppmute - Media key mute controller
//
// Menu-bar app. When interception is enabled, Play/Pause from keyboard
// media keys is captured and replaced with a synthesized
// Control-Shift-Command-A (Zoom's default "mute audio" shortcut on
// macOS). Toggle globally with F5.
//
// We claim MPNowPlayingInfoCenter while intercept is on — NOT to receive
// remote commands (we deliberately don't register MPRemoteCommand
// handlers, since that caused the same physical press to be delivered
// twice and toggle Zoom on-then-off), but to park macOS's media-key
// routing on us and stop `rcd` from auto-launching Music.app whenever no
// one owns the Now Playing role.
//
// Bluetooth/AVRCP support intentionally omitted: acting on remote
// commands requires the MPR handlers, and they conflict with the tap.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MediaPlayer
import OSLog

// MARK: - Bundle ID
let BUNDLE_IDENTIFIER = "com.ppmute"

// MARK: - Version
// version: 1.0.0
let VERSION_STRING = "1.0.0"

// MARK: - Logging

enum LogLevel: String { case info = "INFO ", warn = "WARN ", error = "ERROR" }

struct Log {
    static let osLog = Logger(subsystem: BUNDLE_IDENTIFIER, category: "app")

    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func info (_ category: String, _ msg: String) { emit(.info,  category, msg) }
    static func warn (_ category: String, _ msg: String) { emit(.warn,  category, msg) }
    static func error(_ category: String, _ msg: String) { emit(.error, category, msg) }

    private static func emit(_ level: LogLevel, _ category: String, _ msg: String) {
        let line = "\(df.string(from: Date())) \(level.rawValue) [\(category)] \(msg)"
        print(line)
        fflush(stdout)
        switch level {
        case .info:  osLog.info("[\(category, privacy: .public)] \(msg, privacy: .public)")
        case .warn:  osLog.warning("[\(category, privacy: .public)] \(msg, privacy: .public)")
        case .error: osLog.error("[\(category, privacy: .public)] \(msg, privacy: .public)")
        }
    }
}

// MARK: - NX aux-control constants

let SUBTYPE_MEDIA_KEY: Int16 = 8
let NX_KEYSTATE_DOWN:  Int   = 0x0A
let NX_KEYSTATE_UP:    Int   = 0x0B
let NX_KEYTYPE_PLAY:   Int   = 16

let kVK_F5: CGKeyCode = 96
let kVK_A:  CGKeyCode = 0x00

// MARK: - Feedback sound
//
// Two-tone confirmation so you can hear what happened without looking at the
// screen: Basso (low thud) when you just went muted, Tink (bright, higher)
// when you just went unmuted. Pop is used as a neutral fallback for the rare
// case where Zoom is in a meeting but AX read of the post-toggle state
// fails — you still know an action was posted, you just don't know the
// resulting state.
//
// NSSound is held as a property so repeated presses don't re-allocate;
// stop-then-play restarts cleanly if a previous play is still in-flight.

final class Feedback {
    static let shared = Feedback()

    private let mutedSound:    NSSound?
    private let unmutedSound:  NSSound?
    private let fallbackSound: NSSound?

    private init() {
        mutedSound    = NSSound(named: NSSound.Name("Basso"))
        unmutedSound  = NSSound(named: NSSound.Name("Tink"))
        fallbackSound = NSSound(named: NSSound.Name("Pop"))
        if mutedSound == nil || unmutedSound == nil {
            Log.warn("sound", "system sounds Basso/Tink not fully available; feedback may be partial")
        }
    }

    /// Play the sound matching a post-toggle Zoom state.
    /// `nil` (unknown / AX read failed / not in meeting) plays the fallback.
    func play(for state: ZoomMuteState?) {
        let s: NSSound?
        switch state {
        case .muted?:   s = mutedSound
        case .unmuted?: s = unmutedSound
        default:        s = fallbackSound
        }
        guard let sound = s else { return }
        sound.stop()
        sound.play()
    }
}

// MARK: - Zoom AX bridge
//
// Zoom exposes mute state through its Meeting menu: the row is titled
// "Mute audio" when you're currently UNMUTED (i.e. the action would mute
// you) and "Unmute audio" when you're currently MUTED. When you're not in
// a meeting the item is disabled — we surface that as .noMeeting so the
// caller can pass through the play/pause key to normal media apps.
//
// Reads walk the AX tree read-only and are cheap enough (typically a few
// ms warm) to run on the CGEventTap thread. Zoom's menu bar is populated
// eagerly, so we don't have to open the menu to see the items.
//
// Titles are localized; we match the English variants. If Zoom changes
// wording or the user runs a non-English build, readMuteState() returns
// .noMeeting and the caller falls back to blind toggle.

enum ZoomMuteState: CustomStringConvertible {
    case muted
    case unmuted
    case noMeeting

    var description: String {
        switch self {
        case .muted:     return "muted"
        case .unmuted:   return "unmuted"
        case .noMeeting: return "no-meeting"
        }
    }
}

enum ZoomState {
    // Canonical Zoom for macOS bundle ID. (Zoom Rooms is us.zoom.zr; we
    // don't try to control that.)
    private static let bundleID = "us.zoom.xos"

    static func isRunning() -> Bool {
        return !NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Read current mute state from Zoom's Meeting menu.
    /// Returns nil if Zoom isn't running or its AX tree is inaccessible.
    static func readMuteState() -> ZoomMuteState? {
        guard let zoom = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID).first
        else { return nil }

        let axApp = AXUIElementCreateApplication(zoom.processIdentifier)
        guard let popup = meetingMenu(of: axApp) else { return .noMeeting }

        guard let items = children(of: popup) else { return .noMeeting }
        for item in items {
            guard let title = string(item, kAXTitleAttribute) else { continue }
            // Zoom follows Apple convention: menu-item title describes the
            // ACTION the item would take, not current state. So:
            //   title "Mute Audio"   → item would mute you → you are UNMUTED
            //   title "Unmute Audio" → item would unmute you → you are MUTED
            // Also handled: "Mute My Audio" / "Unmute My Audio" (older builds).
            let lower = title.lowercased()
            if lower == "mute audio" || lower == "mute my audio" {
                return isEnabled(item) ? .unmuted : .noMeeting
            }
            if lower == "unmute audio" || lower == "unmute my audio" {
                return isEnabled(item) ? .muted : .noMeeting
            }
        }
        return .noMeeting
    }

    /// Poll Zoom's menu until the mute state differs from `baseline`, or
    /// until `timeout` elapses. Zoom updates the menu-item title a few
    /// hundred ms after the shortcut lands — a single delayed read isn't
    /// reliable, so we keep looking. Returns the observed post-toggle
    /// state (or `baseline` if the title never changed inside the window).
    static func waitForMuteChange(
        from baseline: ZoomMuteState,
        timeout: TimeInterval = 0.8,
        interval: TimeInterval = 0.05
    ) -> ZoomMuteState {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var latest = baseline
        while ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: interval)
            if let s = readMuteState() {
                latest = s
                if s != baseline { return s }
            }
        }
        return latest
    }

    // MARK: AX walk helpers

    private static func meetingMenu(of axApp: AXUIElement) -> AXUIElement? {
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let raw = menuBarRef,
              CFGetTypeID(raw) == AXUIElementGetTypeID()
        else { return nil }
        let menuBar = raw as! AXUIElement

        guard let topItems = children(of: menuBar) else { return nil }
        for item in topItems {
            guard let title = string(item, kAXTitleAttribute),
                  title == "Meeting"
            else { continue }
            // Each top-level menu-bar item wraps its popup in a single
            // AXMenu child. Grab that.
            if let sub = children(of: item), let popup = sub.first {
                return popup
            }
        }
        return nil
    }

    private static func children(of el: AXUIElement) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                el, kAXChildrenAttribute as CFString, &ref) == .success,
              let arr = ref as? [AXUIElement]
        else { return nil }
        return arr
    }

    private static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success
        else { return nil }
        return ref as? String
    }

    private static func isEnabled(_ el: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                el, kAXEnabledAttribute as CFString, &ref) == .success,
              let b = ref as? Bool
        else { return true }  // assume enabled if attribute missing
        return b
    }
}

// MARK: - Synthetic shortcut + mute orchestrator
//
// handleMutePress() is the single choke point: read pre-state, post the
// shortcut, predict the post-state, play matching feedback. A short
// dedupe window guards against auto-repeat if a key is held.

private let mutePressDedupeInterval: TimeInterval = 0.35
private var lastMutePressAt: TimeInterval = 0
private let mutePressQueue = DispatchQueue(label: "com.ppmute.press")

/// Called from the tap or MPR when a Play/Pause press has arrived and
/// interception is enabled. Returns true if we handled the press (caller
/// should swallow the underlying event); false if the caller should pass
/// the press through to whatever the OS would normally do with it.
@discardableResult
func handleMutePress(source: String) -> Bool {
    // Semantic dedupe: same physical press arriving on both paths.
    let allow: Bool = mutePressQueue.sync {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMutePressAt < mutePressDedupeInterval { return false }
        lastMutePressAt = now
        return true
    }
    if !allow {
        Log.info("press", "suppressed duplicate (trigger=\(source))")
        // We still return true so the second delivery is also swallowed.
        return true
    }

    // Only act when there's actually something to mute/unmute. If Zoom
    // isn't in a meeting we pass through — headphones behave normally.
    let before = ZoomState.readMuteState()
    guard let state = before, state != .noMeeting else {
        Log.info("zoom", "no active meeting (\(before?.description ?? "not-running")); passthrough (trigger=\(source))")
        return false
    }
    Log.info("zoom", "pre-toggle state=\(state) (trigger=\(source))")

    postCtrlShiftCmdA(source: source)

    // Predict the post-state by inversion: we just posted a toggle from a
    // confirmed pre-state. This gives instant, correct feedback regardless
    // of when Zoom eventually refreshes its AX menu (empirically anywhere
    // from ~200 ms to "not until the user opens the menu", which is why
    // an AX poll was unreliable).
    let predicted: ZoomMuteState = (state == .muted) ? .unmuted : .muted
    Log.info("zoom", "post-toggle state=\(predicted) (predicted from toggle)")
    Feedback.shared.play(for: predicted)
    NotificationCenter.default.post(name: .zoomStateChanged, object: predicted)

    // Background sanity check: if Zoom's AX eventually reports something
    // that disagrees with the prediction, log it. This does NOT change the
    // feedback sound — it exists to catch the day the toggle silently
    // fails (Zoom loses focus, shortcut remapped, etc.). Runs off-main so
    // it can't stall the UI, and slower cadence since it's diagnostic.
    DispatchQueue.global(qos: .utility).async {
        let observed = ZoomState.waitForMuteChange(from: state,
                                                    timeout: 2.0,
                                                    interval: 0.10)
        if observed == state {
            Log.warn("zoom", "AX never reported flip from \(state) within 2s — Zoom menu stale or toggle failed")
        } else if observed != predicted {
            Log.warn("zoom", "AX post-toggle=\(observed) disagrees with predicted=\(predicted)")
        }
    }
    return true
}

extension Notification.Name {
    static let zoomStateChanged = Notification.Name("com.ppmute.zoomStateChanged")
}

private let postDedupeInterval: TimeInterval = 0.30
private var lastPostAt: TimeInterval = 0
private let postQueue = DispatchQueue(label: "com.ppmute.post")

func postCtrlShiftCmdA(source: String) {
    let allow: Bool = postQueue.sync {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastPostAt < postDedupeInterval { return false }
        lastPostAt = now
        return true
    }
    if !allow {
        Log.info("send", "suppressed duplicate post (trigger=\(source))")
        return
    }

    let src = CGEventSource(stateID: .combinedSessionState)
    let flags: CGEventFlags = [.maskControl, .maskShift, .maskCommand]
    guard
        let down = CGEvent(keyboardEventSource: src, virtualKey: kVK_A, keyDown: true),
        let up   = CGEvent(keyboardEventSource: src, virtualKey: kVK_A, keyDown: false)
    else {
        Log.error("send", "failed to create synthetic key events")
        return
    }
    down.flags = flags
    up.flags   = flags
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    Log.info("send", "posted Ctrl+Shift+Cmd+A (trigger=\(source))")
}

// MARK: - Controller

final class InterceptController {

    private(set) var isEnabled = false
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    var onStateChanged: (() -> Void)?

    init() {
        installEventTap()
        installNowPlayingClaim()
    }

    func setEnabled(_ enabled: Bool, reason: String) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        Log.info("state", "\(enabled ? "ENABLED" : "DISABLED") (reason=\(reason))")
        updateNowPlayingClaim(active: enabled)
        onStateChanged?()
    }

    // MARK: MPNowPlayingInfoCenter claim
    //
    // Two things needed to stop macOS's Remote Control Daemon (`rcd`)
    // from auto-launching Music.app on the Play key:
    //   1. Own the Now Playing role: set nowPlayingInfo + playbackState.
    //   2. Have a live MPRemoteCommand target for play/pause. Metadata
    //      alone isn't enough — rcd looks for an *active receiver* and
    //      falls back to launching Music if none exists.
    //
    // The tap does all the real work; these handlers exist only to
    // absorb the second delivery of the same physical press. They return
    // .success so rcd considers the command handled and stops there.
    // They deliberately do NOT call handleMutePress() — the tap already
    // ran it. That's how we avoid the on-then-off double-toggle without
    // relying on a dedupe window sized to Zoom's MPR latency.

    private func installNowPlayingClaim() {
        let cc = MPRemoteCommandCenter.shared()
        let sink: (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus = { [weak self] _ in
            guard let self = self, self.isEnabled else { return .commandFailed }
            Log.info("mpr", "sank duplicate media command")
            return .success
        }
        for cmd in [cc.playCommand, cc.pauseCommand, cc.togglePlayPauseCommand] {
            cmd.isEnabled = true
            cmd.addTarget(handler: sink)
        }
        for cmd in [
            cc.nextTrackCommand, cc.previousTrackCommand,
            cc.skipForwardCommand, cc.skipBackwardCommand,
            cc.seekForwardCommand, cc.seekBackwardCommand,
            cc.changePlaybackPositionCommand, cc.changePlaybackRateCommand,
            cc.ratingCommand, cc.likeCommand, cc.dislikeCommand,
            cc.bookmarkCommand,
        ] {
            cmd.isEnabled = false
        }
        Log.info("mpr", "registered no-op play/pause sink")
    }

    private func updateNowPlayingClaim(active: Bool) {
        let center = MPNowPlayingInfoCenter.default()
        if active {
            center.nowPlayingInfo = [
                MPMediaItemPropertyTitle:                    "ppmute",
                MPMediaItemPropertyArtist:                   "Mute controller",
                MPNowPlayingInfoPropertyPlaybackRate:        1.0,
                MPMediaItemPropertyPlaybackDuration:         0.0,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            ]
            center.playbackState = .playing
        } else {
            center.playbackState = .stopped
            center.nowPlayingInfo = nil
        }
    }

    func toggle(reason: String) { setEnabled(!isEnabled, reason: reason) }

    // MARK: CGEventTap

    private func installEventTap() {
        let mask = CGEventMask((1 << 14) | (1 << CGEventType.keyDown.rawValue)
                             | (1 << CGEventType.keyUp.rawValue))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            let ctrl = Unmanaged<InterceptController>
                .fromOpaque(userInfo!).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                Log.warn("tap", "tap disabled by system (\(type.rawValue)); re-enabling")
                if let p = ctrl.tapPort { CGEvent.tapEnable(tap: p, enable: true) }
                return Unmanaged.passUnretained(event)
            }

            // --- F5 toggle: unconditional (intercept raw F5 to avoid dictation) ---
            if type == .keyDown || type == .keyUp {
                let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
                if keyCode == kVK_F5 {
                    if type == .keyDown {
                        Log.info("hotkey", "F5 pressed -> toggle")
                        DispatchQueue.main.async { ctrl.toggle(reason: "F5") }
                    }
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }

            // --- systemDefined media keys: only when isEnabled ---
            guard let ns = NSEvent(cgEvent: event),
                  ns.subtype.rawValue == SUBTYPE_MEDIA_KEY
            else {
                return Unmanaged.passUnretained(event)
            }
            let code  = (ns.data1 & 0xFFFF0000) >> 16
            let state = (ns.data1 & 0x0000FF00) >> 8
            guard code == NX_KEYTYPE_PLAY else {
                return Unmanaged.passUnretained(event)
            }

            if !ctrl.isEnabled {
                Log.info("tap", "PLAY_PAUSE seen but interception off; passthrough")
                return Unmanaged.passUnretained(event)
            }

            let stateName = state == NX_KEYSTATE_DOWN ? "DOWN"
                          : state == NX_KEYSTATE_UP   ? "UP"
                          : "0x\(String(state, radix: 16))"
            Log.info("tap", "PLAY_PAUSE \(stateName) seen (source=keyboard/HID)")

            // Only DOWN drives an action; UP is swallowed alongside so the
            // OS doesn't see a stray release for an event whose DOWN we ate.
            // Consumption tracks the DOWN decision.
            struct LastPress { static var swallow = false }
            if state == NX_KEYSTATE_DOWN {
                LastPress.swallow = handleMutePress(source: "keyboard/HID")
                return LastPress.swallow ? nil : Unmanaged.passUnretained(event)
            }
            return LastPress.swallow ? nil : Unmanaged.passUnretained(event)
        }

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) else {
            Log.error("tap", "CGEvent.tapCreate returned nil (Accessibility not granted?)")
            return
        }
        tapPort = port

        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = src
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        Log.info("tap", "installed session-tap (systemDefined + keyDown/keyUp)")
    }

}

// MARK: - Menu bar UI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    let controller = InterceptController()
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var statusLine: NSMenuItem!
    private var zoomLine: NSMenuItem!
    private var dockMenu: NSMenu!

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("app", "ppmute starting")
        promptAccessibilityIfNeeded()
        buildStatusItem()
        buildDockMenu()
        refreshUI()

        // Refresh the "Zoom:" line whenever a press has completed a round-trip.
        NotificationCenter.default.addObserver(
            forName: .zoomStateChanged, object: nil, queue: .main
        ) { [weak self] note in
            self?.refreshZoomLine(state: note.object as? ZoomMuteState)
        }

        Log.info("app", "ready — press F5 to enable, or use Dock/Menu bar")
    }

    // NSApplication asks the delegate for the Dock menu on right-click.
    // Returning it here is the supported API — NSDockTile does NOT expose a
    // `menu` KVC key, so `dockTile.setValue(_:forKey: "menu")` crashes with
    // NSUnknownKeyException on modern macOS.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        return dockMenu
    }

    private func buildDockMenu() {
        let menu = NSMenu(title: "ppmute")
        let toggle = NSMenuItem(
            title: "Toggle Interception",
            action: #selector(toggleFromDock(_:)),
            keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: "Quit ppmute",
            action: #selector(quit(_:)),
            keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        dockMenu = menu
    }

    private func promptAccessibilityIfNeeded() {
        let optKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([optKey: true] as CFDictionary)
        Log.info("perm", "Accessibility trusted=\(trusted)")
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.delegate = self

        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        zoomLine = NSMenuItem(title: "Zoom: —", action: nil, keyEquivalent: "")
        zoomLine.isEnabled = false
        menu.addItem(zoomLine)

        menu.addItem(.separator())

        toggleItem = NSMenuItem(
            title: "Intercept Play/Pause",
            action: #selector(toggle(_:)),
            keyEquivalent: "i")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let hint = NSMenuItem(title: "Global shortcut: F5", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit ppmute",
            action: #selector(quit(_:)),
            keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func refreshUI() {
        let on = controller.isEnabled
        let symbol = on ? "headphones.circle.fill" : "headphones"
        let img = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: on ? "Intercepting" : "Idle")
        img?.isTemplate = !on
        statusItem.button?.image = img
        statusItem.button?.contentTintColor = on ? NSColor.controlAccentColor : nil

        toggleItem.state = on ? .on : .off
        statusLine.title = on
            ? "Play/Pause: intercepting"
            : "Play/Pause: passthrough"
    }

    fileprivate func refreshZoomLine(state: ZoomMuteState?) {
        // Called both on demand (menu opening) and reactively from
        // .zoomStateChanged. Both flows resolve state the same way.
        let resolved = state ?? (ZoomState.isRunning() ? ZoomState.readMuteState() : nil)
        switch resolved {
        case .muted?:     zoomLine.title = "Zoom: muted"
        case .unmuted?:   zoomLine.title = "Zoom: unmuted"
        case .noMeeting?: zoomLine.title = "Zoom: no meeting"
        case nil:         zoomLine.title = "Zoom: not running"
        }
    }

    // NSMenuDelegate — refresh the Zoom line right before the menu opens
    // so the user sees a fresh read, not a stale one.
    func menuWillOpen(_ menu: NSMenu) {
        refreshZoomLine(state: nil)
    }

    @objc func toggleFromDock(_ sender: Any?) { controller.toggle(reason: "dock") }
    @objc private func toggle(_ sender: Any?) { controller.toggle(reason: "menu") }
    @objc func quit(_ sender: Any?)   {
        Log.info("app", "quit requested")
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.setEnabled(false, reason: "quit")
        Log.info("app", "bye")
    }
}

// MARK: - Main

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

// Dock tile:
//   * Dock menu is served by AppDelegate.applicationDockMenu(_:).
//   * Icon is changed via NSApp.applicationIconImage (NSDockTile has no
//     KVC-accessible `image` key — earlier attempts crashed here).
//   * Badge uses the real `badgeLabel` property directly.
func updateDockTile(on: Bool) {
    let symbol = on ? "headphones.circle.fill" : "headphones"
    if let icon = NSImage(systemSymbolName: symbol,
                          accessibilityDescription: on ? "Intercepting" : "Idle") {
        // Template rendering only applies to menu bar / toolbars; the Dock
        // wants a full-color icon, so leave isTemplate = false here.
        app.applicationIconImage = icon
    }
    app.dockTile.badgeLabel = on ? "ON" : nil
    app.dockTile.display()
}

delegate.controller.onStateChanged = { [weak delegate] in
    guard let delegate = delegate else { return }
    updateDockTile(on: delegate.controller.isEnabled)
}

// Initial Dock tile state.
updateDockTile(on: false)

app.run()
