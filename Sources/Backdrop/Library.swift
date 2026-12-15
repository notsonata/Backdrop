import AVFoundation
import AppKit

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Video: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var fileName: String
}

enum DesktopScaling: String, Codable, CaseIterable {
    case fill = "Fill"
    case fit = "Fit"
}

/// Everything that survives a relaunch.
struct SavedState: Codable {
    var videos: [Video] = []
    var desktopID: String?
    var lockID: String?
    var pauseOnBattery = false
    /// Optional so libraries saved before this existed still open. Missing means on.
    var keepsRunning: Bool?
    var showsMenuBarIcon: Bool?
    var desktopScaling: DesktopScaling?
    /// Play a screen-sized copy on the desktop instead of the original. Missing means on.
    var optimizesDesktop: Bool?
    /// Missing means 20%. Zero turns off the low-battery pause.
    var pauseBelowBattery: Int?
    var pauseInLowPowerMode: Bool?
    /// Missing means off: pausing behind maximised windows looks like a fault.
    var pauseWhenCovered: Bool?

    func shouldPauseDesktop(locked: Bool, asleep: Bool, manuallyPaused: Bool, onBattery: Bool,
                            batteryLevel: Int?, lowPowerMode: Bool, covered: Bool) -> Bool {
        locked || asleep || manuallyPaused
            || (onBattery && (pauseOnBattery || (batteryLevel.map { $0 < (pauseBelowBattery ?? 20) } ?? false)))
            || ((pauseInLowPowerMode ?? true) && lowPowerMode)
            || ((pauseWhenCovered ?? false) && covered)
    }
}

/// Backdrop's own copies of the imported videos, plus `library.json`.
struct Library {
    let root: URL
    private(set) var state: SavedState

    static let defaultRoot = URL.applicationSupportDirectory.appending(path: "Backdrop")

    init(root: URL = Library.defaultRoot) throws {
        self.root = root
        try FileManager.default.createDirectory(
            at: root.appending(path: "Videos"), withIntermediateDirectories: true)
        let file = root.appending(path: "library.json")
        if FileManager.default.fileExists(atPath: file.path) {
            // A damaged file must surface as an error, not be overwritten by an empty library.
            state = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: file))
        } else {
            state = SavedState()
        }
    }

    /// Saves the change first, so memory never disagrees with disk if saving fails.
    mutating func update(_ change: (inout SavedState) -> Void) throws {
        var next = state
        change(&next)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(next).write(to: root.appending(path: "library.json"), options: .atomic)
        state = next
    }

    mutating func add(_ video: Video) throws {
        do { try update { $0.videos.append(video) } } catch {
            deleteFiles(of: video)
            throw error
        }
    }

    func url(of video: Video) -> URL { root.appending(path: "Videos/\(video.fileName)") }
    func thumbnail(of video: Video) -> URL { root.appending(path: "Videos/\(video.id).png") }
    func video(_ id: String?) -> Video? { state.videos.first { $0.id == id } }

    /// Copies a video in and returns the new entry. Pass it to `add` to keep it.
    func copyIn(_ source: URL, title: String? = nil) async throws -> Video {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let resolved = source.resolvingSymlinksInPath()
        let asset = AVURLAsset(url: resolved)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty,
              try await asset.load(.isPlayable) else {
            throw Failure("“\(source.lastPathComponent)” isn’t a video macOS can play.")
        }
        let id = UUID().uuidString
        let video = Video(
            id: id,
            title: title ?? source.deletingPathExtension().lastPathComponent,
            fileName: "\(id).\(source.pathExtension.lowercased())")
        do {
            try FileManager.default.copyItem(at: resolved, to: url(of: video))
        } catch {
            deleteFiles(of: video)
            throw error
        }
        try? await writePoster(of: AVURLAsset(url: url(of: video)), to: thumbnail(of: video))
        return video
    }

    var desktopCopies: URL { root.appending(path: "Desktop") }
    var desktopStaging: URL { desktopCopies.appending(path: "Converting") }

    func desktopCopy(of video: Video, for display: CGSize) -> URL {
        desktopCopies.appending(path: "\(video.id)-\(Int(display.width))x\(Int(display.height)).mov")
    }

    func deleteFiles(of video: Video) {
        try? FileManager.default.removeItem(at: url(of: video))
        try? FileManager.default.removeItem(at: thumbnail(of: video))
        let copies = try? FileManager.default.contentsOfDirectory(at: desktopCopies, includingPropertiesForKeys: nil)
        for copy in copies ?? [] where copy.lastPathComponent.hasPrefix("\(video.id)-") {
            try? FileManager.default.removeItem(at: copy)
        }
    }
}

func writePoster(of asset: AVAsset, to url: URL) async throws {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 640, height: 640)
    let image = try await generator.image(at: .zero).image
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw Failure("Couldn’t create a thumbnail.")
    }
    try png.write(to: url, options: .atomic)
}
