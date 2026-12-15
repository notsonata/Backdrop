import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var model: Model!
    private var window: NSWindow?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let keepsRunning = (try? Library())?.state.keepsRunning ?? true
        // Turned off since launchd loaded the job: exit cleanly, so it stops restarting us.
        if KeepAlive.isSupervised && !keepsRunning { exit(0) }
        // The supervised copy takes over from this one and opens the window.
        if !KeepAlive.isSupervised, keepsRunning, KeepAlive.handOver() { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: KeepAlive.label)
            .filter { $0 != .current }
        others.forEach { $0.terminate() }

        do { model = try Model() } catch {
            let alert = NSAlert()
            alert.messageText = "Backdrop couldn’t open its library"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return NSApp.terminate(nil)
        }
        model.onMenuBarPreferenceChanged = { [weak self] in self?.updateStatusItem() }
        updateStatusItem()
        installMainMenu()

        // launchd starts us at login or after a crash, so stay quiet unless you opened the app.
        if !KeepAlive.isSupervised || !others.isEmpty { openLibrary() }
    }

    private func updateStatusItem() {
        if model.library.state.showsMenuBarIcon ?? true {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "play.rectangle.on.rectangle", accessibilityDescription: "Backdrop")
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
        } else if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    private func installMainMenu() {
        let bar = NSMenu()
        let application = NSMenuItem()
        let menu = NSMenu(title: "Backdrop")
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Backdrop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        application.submenu = menu
        bar.addItem(application)

        let file = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.submenu = fileMenu
        bar.addItem(file)
        NSApp.mainMenu = bar
    }

    /// Quitting halfway through a removal would leave files nothing knows about, so let it finish first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isReleasing else { return .terminateNow }
        model.onReleased = { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openLibrary()
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Open Backdrop", action: #selector(openLibrary), keyEquivalent: "").target = self
        let pause = menu.addItem(withTitle: model.paused ? "Resume Desktop Video" : "Pause Desktop Video",
                                 action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit and Stop Desktop Video",
                     action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
    }

    @objc private func togglePause() { model.paused.toggle() }

    func windowWillClose(_ notification: Notification) {
        window?.toolbar = nil
        window?.contentViewController = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }

    @objc private func openLibrary() { openWindow(settings: false) }
    @objc private func openSettings() { openWindow(settings: true) }

    private func openWindow(settings: Bool) {
        guard let model else { return }  // Handing over to the supervised copy.
        model.showsSettings = settings
        if window == nil {
            let content = NSHostingController(rootView: LibraryView(model: model))
            content.sizingOptions = .minSize
            let new = NSWindow(contentViewController: content)
            new.title = "Backdrop"
            new.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            new.isReleasedWhenClosed = false
            new.delegate = self
            new.setContentSize(NSSize(width: 920, height: 580))
            new.center()
            new.setFrameAutosaveName("Library")
            window = new
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

/// `Backdrop import <file> <title>`, `lock <title>`, `reset`: the same operations without the window.
func runCommand(_ arguments: [String]) async throws {
    var library = try Library()
    switch arguments.first {
    case "import" where arguments.count == 3:
        try library.add(try await library.copyIn(URL(filePath: arguments[1]), title: arguments[2]))
    case "lock" where arguments.count == 2:
        guard let video = library.state.videos.first(where: { $0.title == arguments[1] }) else {
            throw Failure("No video is called “\(arguments[1])”.")
        }
        try await LockScreen().apply(video, source: library.url(of: video), library: library.state.videos) { _ in }
        try library.update { $0.lockID = video.id }
    case "reset" where arguments.count == 1:
        try await LockScreen().release(library.state.videos.map(\.id), keeping: [])
        try library.update { $0.lockID = nil }
    default:
        throw Failure("Usage: Backdrop [import <file> <title> | lock <title> | reset]")
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if let first = arguments.first, !first.hasPrefix("-") {
    do { try await runCommand(arguments) } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
} else {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
}
