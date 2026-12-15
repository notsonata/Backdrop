import AVFoundation
import AppKit
import IOKit.graphics
import IOKit.ps
import ImageIO
import os

/// Loops silently behind the desktop icons, keeping the last frame visible when paused.
@MainActor
final class DesktopPlayer {
    @MainActor
    private final class Playback {
        let original: URL
        let url: URL
        let player = AVQueuePlayer()
        let looper: AVPlayerLooper
        var layers: [AVPlayerLayer] = []
        var observers: [NSKeyValueObservation] = []
        var loopObserver: NSKeyValueObservation?
        var startTime: CMTime?
        var seeking = false

        init(original: URL, url: URL) {
            self.original = original
            self.url = url
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        }

        func remove() {
            player.pause()
            layers.forEach { $0.removeFromSuperlayer() }
            looper.disableLooping()
            player.removeAllItems()
        }
    }

    private let log = Logger(subsystem: "local.backdrop", category: "Desktop")
    private var windows: [NSWindow] = []
    private var active: Playback?
    private var pending: Playback?
    private var original: URL?
    private var copy: URL?
    private var poster: CGImage?
    private var failed: Set<URL> = []
    private var locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    private var asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
    private var playing = false
    private var timer: Timer?
    private var onBattery = false
    private var batteryLevel: Int?
    private var lowPowerMode = false
    private var settings = SavedState()
    var onDisplayChanged: (() -> Void)?
    var userPaused = false { didSet { updatePlayback() } }

    init() {
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (DesktopPlayer) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
        }
        let distributed = DistributedNotificationCenter.default()
        on(distributed, .init("com.apple.screenIsLocked")) { $0.locked = true; $0.updatePlayback() }
        on(distributed, .init("com.apple.screenIsUnlocked")) { $0.locked = false; $0.updatePlayback() }
        let workspace = NSWorkspace.shared.notificationCenter
        on(workspace, NSWorkspace.screensDidSleepNotification) { $0.asleep = true; $0.updatePlayback() }
        on(workspace, NSWorkspace.screensDidWakeNotification) { $0.asleep = false; $0.updatePower() }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            on(workspace, name) { $0.updatePlayback() }
        }
        on(.default, NSApplication.didChangeScreenParametersNotification) {
            $0.rebuildWindows()
            $0.onDisplayChanged?()
            $0.updatePlayback()
        }
        on(.default, .NSProcessInfoPowerStateDidChange) { $0.updatePower() }

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            let player = Unmanaged<DesktopPlayer>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { player.updatePower() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        updatePower()
    }

    static var largestDisplay: CGSize? {
        NSScreen.screens.compactMap { screen -> CGSize? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            let modes = CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode]
            guard let mode = modes?.first(where: { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 })
                    ?? CGDisplayCopyDisplayMode(id) else { return nil }
            let rotated = Int(CGDisplayRotation(id)) % 180 != 0
            return CGSize(width: rotated ? mode.pixelHeight : mode.pixelWidth,
                          height: rotated ? mode.pixelWidth : mode.pixelHeight)
        }.max { $0.width * $0.height < $1.width * $1.height }
    }

    func apply(_ settings: SavedState) {
        self.settings = settings
        for playback in [active, pending].compactMap({ $0 }) {
            for layer in playback.layers { applyScaling(to: layer) }
        }
        windows.compactMap { $0.contentView?.layer }.forEach(applyScaling)
        updatePlayback()
    }

    /// `poster` sits behind the video, so a gap never shows macOS's own wallpaper, which is the lock screen's.
    func show(_ original: URL?, copy: URL?, poster: URL?) {
        if original != self.original {
            self.poster = poster.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            windows.forEach { $0.contentView?.layer?.contents = self.poster }
        }
        self.original = original
        self.copy = copy
        if original == nil {
            active?.remove()
            pending?.remove()
            active = nil
            pending = nil
            rebuildWindows()
        } else if windows.isEmpty {
            rebuildWindows()
        }
        updatePlayback()
    }

    private func applyScaling(to layer: CALayer) {
        let fit = settings.desktopScaling == .fit
        (layer as? AVPlayerLayer)?.videoGravity = fit ? .resizeAspect : .resizeAspectFill
        layer.contentsGravity = fit ? .resizeAspect : .resizeAspectFill
    }

    private func rebuildWindows() {
        let old = windows
        windows = original == nil ? [] : NSScreen.screens.map { screen in
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.ignoresMouseEvents = true
            window.hasShadow = false
            window.backgroundColor = .black
            let layer = CALayer()
            layer.backgroundColor = CGColor.black
            layer.contents = poster
            applyScaling(to: layer)
            let view = NSView()
            view.layer = layer
            view.wantsLayer = true
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            return window
        }
        // The current player sits above its replacement until the replacement has a frame.
        if let active { attachLayers(to: active) }
        if let pending { attachLayers(to: pending) }
        windows.forEach { $0.orderFrontRegardless() }
        old.forEach { $0.orderOut(nil) }
        commitReadyPlayback()
    }

    private func attachLayers(to playback: Playback) {
        playback.observers.removeAll()
        let old = playback.layers
        playback.layers = windows.compactMap { window in
            guard let host = window.contentView?.layer else { return nil }
            let layer = AVPlayerLayer(player: playback.player)
            applyScaling(to: layer)
            layer.frame = host.bounds
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            host.insertSublayer(layer, at: 0)
            return layer
        }
        old.forEach { $0.removeFromSuperlayer() }
        if playback === pending {
            playback.observers = playback.layers.map { layer in
                layer.observe(\.isReadyForDisplay, options: .new) { [weak self] _, _ in
                    Task { @MainActor in self?.commitReadyPlayback() }
                }
            }
        }
    }

    private func preparePlayback() {
        // While paused, only a newly chosen video is prepared, so its first frame shows.
        guard let original, !windows.isEmpty, playing || active?.original != original else { return }
        let next = copy.flatMap { failed.contains($0) ? nil : $0 } ?? original
        guard !failed.contains(next), pending?.url != next else { return }
        pending?.remove()
        pending = nil
        guard active?.url != next else { return }

        let playback = Playback(original: original, url: next)
        if let active, active.original == original,
           let time = active.player.currentItem?.currentTime(), time.seconds > 0 {
            playback.startTime = time
        }
        pending = playback
        attachLayers(to: playback)
        playback.loopObserver = playback.looper.observe(\.status, options: [.initial, .new]) { [weak self, weak playback] looper, _ in
            guard looper.status == .failed else { return }
            Task { @MainActor in
                guard let self, let playback, playback === self.pending || playback === self.active else { return }
                self.playbackFailed(playback.url)
            }
        }
        if playing && playback.startTime == nil { playback.player.play() }
        commitReadyPlayback()
    }

    private func commitReadyPlayback() {
        guard let pending, !pending.seeking, !pending.layers.isEmpty,
              pending.layers.allSatisfy(\.isReadyForDisplay) else { return }

        if let time = pending.startTime {
            // The queue may still be empty during setup. Seek once AVFoundation has decoded a frame.
            pending.startTime = nil
            pending.seeking = true
            pending.player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak pending] finished in
                Task { @MainActor in
                    guard let self, let pending, pending === self.pending else { return }
                    pending.seeking = false
                    if !finished { self.log.notice("Couldn’t align the replacement with the paused frame") }
                    if self.playing { pending.player.play() }
                    self.commitReadyPlayback()
                }
            }
            return
        }
        active?.remove()
        active = pending
        self.pending = nil
        pending.observers.removeAll()
        log.notice("Frame ready: \(pending.url == pending.original ? "original" : "desktop copy", privacy: .public)")
    }

    private func playbackFailed(_ url: URL) {
        guard pending?.url == url || active?.url == url else { return }
        failed.insert(url)
        if pending?.url == url {
            pending?.remove()
            pending = nil
        }
        log.error("Playback failed: \(url.lastPathComponent, privacy: .public)")
        preparePlayback()
    }

    private func updatePlayback() {
        let covered = original != nil && !locked && !asleep && (settings.pauseWhenCovered ?? false) && desktopCovered()
        let play = original != nil && !settings.shouldPauseDesktop(
            locked: locked, asleep: asleep, manuallyPaused: userPaused, onBattery: onBattery,
            batteryLevel: batteryLevel, lowPowerMode: lowPowerMode, covered: covered)
        if playing != play {
            playing = play
            if !play && active != nil {
                pending?.remove()
                pending = nil
            }
            for playback in [active, pending].compactMap({ $0 }) {
                if play { playback.player.play() }
                if !play { playback.player.pause() }
            }
            log.notice("Playback \(play ? "resumed" : "paused", privacy: .public) (covered: \(covered))")
        }
        preparePlayback()

        if original != nil && !locked && !asleep && (settings.pauseWhenCovered ?? false) {
            if timer == nil {
                let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updatePlayback() }
                }
                timer.tolerance = 0.25
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func updatePower() {
        onBattery = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? == kIOPMBatteryPowerKey
        batteryLevel = onBattery ? batteryPercent() : nil
        lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        updatePlayback()
    }

    private func batteryPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let battery = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  battery[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = battery[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = battery[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return current * 100 / maximum
        }
        return nil
    }

    private func desktopCovered() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]], !NSScreen.screens.isEmpty else { return false }
        let normal = CGWindowLevelForKey(.normalWindow)
        let rectangles = windows.compactMap { item -> CGRect? in
            guard item[kCGWindowLayer as String] as? Int32 == normal,
                  item[kCGWindowAlpha as String] as? Double == 1,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
        return NSScreen.screens.allSatisfy { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            // A maximized window leaves the menu bar (and sometimes the Dock) visible.
            let full = CGDisplayBounds(id), visible = screen.visibleFrame
            let desktop = CGRect(x: full.minX + visible.minX - screen.frame.minX,
                                 y: full.minY + screen.frame.maxY - visible.maxY,
                                 width: visible.width, height: visible.height)
            var exposed = [desktop]
            for rectangle in rectangles {
                exposed = exposed.flatMap { area -> [CGRect] in
                    let overlap = area.intersection(rectangle)
                    guard !overlap.isEmpty else { return [area] }
                    return [
                        CGRect(x: area.minX, y: area.minY, width: overlap.minX - area.minX, height: area.height),
                        CGRect(x: overlap.maxX, y: area.minY, width: area.maxX - overlap.maxX, height: area.height),
                        CGRect(x: overlap.minX, y: area.minY, width: overlap.width, height: overlap.minY - area.minY),
                        CGRect(x: overlap.minX, y: overlap.maxY, width: overlap.width, height: area.maxY - overlap.maxY),
                    ].filter { !$0.isEmpty }
                }
                if exposed.isEmpty { return true }
            }
            return false
        }
    }
}
