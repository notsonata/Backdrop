import AppKit
import os

@MainActor
final class Model: ObservableObject {
    @Published private(set) var library: Library
    @Published private(set) var busy: String?
    @Published private(set) var progress = 0.0
    @Published var error: String?
    @Published var showsSettings = false
    @Published var paused = false { didSet { desktop.userPaused = paused } }

    /// True while macOS is being moved off videos that are about to be deleted.
    private(set) var isReleasing = false
    var onReleased: (() -> Void)?
    var onMenuBarPreferenceChanged: (() -> Void)?

    private let desktop = DesktopPlayer()
    private let lockScreen = LockScreen()
    private let log = Logger(subsystem: "local.backdrop", category: "Desktop")
    private var conversion: Task<Void, Never>?
    private var display: CGSize?
    private var failedCopies: Set<URL> = []

    init() throws {
        library = try Library()
        lockScreen.removeAbandonedConversions()
        try? FileManager.default.removeItem(at: library.desktopStaging)
        desktop.apply(library.state)
        desktop.onDisplayChanged = { [weak self] in self?.displayChanged() }
        displayChanged()
    }

    var pauseOnBattery: Bool {
        get { library.state.pauseOnBattery }
        set { setPreference(\.pauseOnBattery, to: newValue) }
    }

    func setPreference<Value>(_ key: WritableKeyPath<SavedState, Value>, to value: Value) {
        attempt {
            let wasVisible = library.state.showsMenuBarIcon ?? true
            let wasOptimized = library.state.optimizesDesktop ?? true
            try library.update { $0[keyPath: key] = value }
            desktop.apply(library.state)
            if wasVisible != (library.state.showsMenuBarIcon ?? true) { onMenuBarPreferenceChanged?() }
            if wasOptimized != (library.state.optimizesDesktop ?? true) {
                showDesktop()
                prepareDesktopCopy()
            }
        }
    }

    var keepsRunning: Bool {
        get { library.state.keepsRunning ?? true }
        set {
            let before = library.state.keepsRunning
            attempt {
                try library.update { $0.keepsRunning = newValue }
                do {
                    if !newValue {
                        try KeepAlive.uninstall()
                    } else {
                        try KeepAlive.install()
                        // On success, the supervised copy replaces this one.
                        if !KeepAlive.isSupervised && !KeepAlive.handOver() {
                            throw Failure("macOS wouldn’t keep Backdrop running in the background.")
                        }
                    }
                } catch {
                    try? library.update { $0.keepsRunning = before }
                    throw error
                }
            }
        }
    }

    func add(_ urls: [URL]) async {
        await work("Adding videos…") {
            for url in urls {
                try self.library.add(try await self.library.copyIn(url))
            }
        }
    }

    func rename(_ video: Video, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        attempt {
            try library.update { state in
                if let index = state.videos.firstIndex(where: { $0.id == video.id }) { state.videos[index].title = title }
            }
        }
    }

    func setDesktop(_ video: Video?) {
        attempt {
            try library.update { $0.desktopID = video?.id }
            showDesktop()
            prepareDesktopCopy()
        }
    }

    func setLockScreen(_ video: Video) async {
        await work("Preparing “\(video.title)” for the lock screen…") {
            try await self.lockScreen.apply(video, source: self.library.url(of: video),
                                            library: self.library.state.videos) { value in
                Task { @MainActor in self.progress = value }
            }
            try self.library.update { $0.lockID = video.id }
        }
    }

    func resetLockScreen() async {
        await work("Restoring the macOS lock screen…") {
            self.isReleasing = true
            defer { self.finishReleasing() }
            try await self.release(self.library.state.videos, keeping: []) { $0.lockID = nil }
        }
    }

    func remove(_ video: Video) async {
        await work("Removing “\(video.title)”…") {
            self.isReleasing = true
            defer { self.finishReleasing() }
            try await self.release([video], keeping: self.library.state.videos.filter { $0 != video }) { state in
                state.videos.removeAll { $0.id == video.id }
                if state.lockID == video.id { state.lockID = nil }
                if state.desktopID == video.id { state.desktopID = nil }
            }
            self.showDesktop()
            self.conversion?.cancel()
            await self.conversion?.value
            self.library.deleteFiles(of: video)
            self.prepareDesktopCopy()
        }
    }

    private func displayChanged() {
        let largest = DesktopPlayer.largestDisplay
        guard display != largest || conversion == nil else { return }
        display = largest
        showDesktop()
        prepareDesktopCopy()
    }

    private func showDesktop() {
        guard let video = library.video(library.state.desktopID) else {
            desktop.show(nil, copy: nil, poster: nil)
            return
        }
        let optimized = library.state.optimizesDesktop ?? true
        let copy = (optimized ? display : nil).map { library.desktopCopy(of: video, for: $0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        desktop.show(library.url(of: video), copy: copy, poster: library.thumbnail(of: video))
    }

    /// Makes a screen-sized copy of the chosen desktop video. The original plays until it's ready.
    private func prepareDesktopCopy() {
        let previous = conversion
        previous?.cancel()
        guard library.state.optimizesDesktop ?? true, let display,
              let video = library.video(library.state.desktopID) else { return }
        let copy = library.desktopCopy(of: video, for: display)
        conversion = Task(priority: .utility) { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, !failedCopies.contains(copy),
                  !FileManager.default.fileExists(atPath: copy.path) else { return }
            do {
                try await AerialEncoder.encode(library.url(of: video), to: copy, staging: library.desktopStaging,
                                               desktopDisplay: display) { _ in }
                if !Task.isCancelled { showDesktop() }
            } catch {
                guard !Task.isCancelled else { return }
                failedCopies.insert(copy)
                log.error("Desktop copy failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func finishReleasing() {
        isReleasing = false
        onReleased?()
        onReleased = nil
    }

    /// Saves the library change before touching macOS, and undoes it if macOS can't let go of the videos.
    private func release(_ videos: [Video], keeping: [Video], _ change: (inout SavedState) -> Void) async throws {
        let before = library.state
        try library.update(change)
        do { try await lockScreen.release(videos.map(\.id), keeping: keeping) } catch {
            try? library.update { $0 = before }
            throw error
        }
    }

    /// Runs one job at a time and shows any failure in the window.
    private func work(_ label: String, _ job: @escaping @MainActor () async throws -> Void) async {
        guard busy == nil else { return }
        busy = label
        progress = 0
        defer { busy = nil }
        do { try await job() } catch { self.error = error.localizedDescription }
    }

    private func attempt(_ job: () throws -> Void) {
        do { try job() } catch { self.error = error.localizedDescription }
    }
}
