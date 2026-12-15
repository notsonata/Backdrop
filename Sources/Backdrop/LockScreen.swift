import AVFoundation
import Foundation

/// Shows a video on the lock screen through macOS's own aerial wallpaper player.
///
/// None of this is public API. macOS reads a catalog of aerials; we hand it a copy of Apple's catalog
/// with our video added, then select that video in the wallpaper store. Apple's files are never edited.
/// Catalog override approach learned from Loomwall, store format from Mayfly's Wallpaper Lab (both MIT).
struct LockScreen {
    static let categoryID = "B4C6D809-0000-4B44-9A11-4261636B6472"
    static let subcategoryID = "B4C6D809-0001-4B44-9A11-4261636B6472"
    static let provider = "com.apple.wallpaper.choice.aerials"
    static let videoKey = "url-4K-SDR-240FPS"
    static let prefsDomain = "com.apple.wallpaper.aerial" as CFString
    static let pathKey = "AerialManifestLocalPathOverride" as CFString
    static let forceKey = "AerialManifestForceLocal" as CFString

    var wallpaperRoot = URL.applicationSupportDirectory.appending(path: "com.apple.wallpaper")
    var backupRoot = Library.defaultRoot

    private var aerials: URL { wallpaperRoot.appending(path: "aerials") }
    private var store: URL { wallpaperRoot.appending(path: "Store/Index.plist") }
    private var catalog: URL { aerials.appending(path: "backdrop/entries.json") }
    private func movie(_ id: String) -> URL { aerials.appending(path: "videos/\(id).mov") }
    private func poster(_ id: String) -> URL { aerials.appending(path: "thumbnails/\(id).png") }

    private var staging: URL { backupRoot.appending(path: "Converting") }

    /// Removes a conversion left behind if Backdrop quit partway through one.
    func removeAbandonedConversions() { try? FileManager.default.removeItem(at: staging) }

    /// `library` is every video Backdrop has, so the ones already converted stay in the catalog.
    /// If switching fails, macOS can then still find the previous one.
    func apply(_ video: Video, source: URL, library: [Video],
               progress: @escaping @Sendable (Double) -> Void) async throws {
        for folder in ["videos", "thumbnails", "backdrop"] {
            try FileManager.default.createDirectory(
                at: aerials.appending(path: folder), withIntermediateDirectories: true)
        }
        if !FileManager.default.fileExists(atPath: movie(video.id).path) {
            try await AerialEncoder.encode(source, to: movie(video.id), staging: staging, progress: progress)
        }
        try markAsDownloaded(movie(video.id))
        try await writePoster(of: AVURLAsset(url: movie(video.id)), to: poster(video.id))
        try writeCatalog(library)
        try setOverride(path: catalog.path)

        try writeStore(Self.selecting(video.id, in: readStore()))
        try await restartAgent()
        guard try Self.selectedID(in: readStore()) == video.id else {
            throw Failure("macOS didn’t keep the new lock screen. If another wallpaper app is open, quit it and try again.")
        }
    }

    /// macOS re-downloads an aerial when this attribute doesn't match the catalog's URL for it.
    private func markAsDownloaded(_ movie: URL) throws {
        let source = Data(movie.absoluteString.utf8)
        let status = source.withUnsafeBytes { setxattr(movie.path, "SourceURL", $0.baseAddress, $0.count, 0, 0) }
        if status != 0 { throw Failure("Couldn’t label the video (\(String(cString: strerror(errno)))).") }
    }

    /// Deletes converted videos, first moving any wallpaper slot that uses one to Apple's default aerial.
    /// Slots set to anything else are left alone. With nothing left to keep, the catalog override goes too.
    func release(_ ids: [String], keeping: [Video]) async throws {
        let ids = Set(ids)
        let root = try readStore()
        let inUse = !Self.assetIDs(in: root).isDisjoint(with: ids)
        let oldCatalog = try? Data(contentsOf: catalog)
        let overrideWasOurs = CFPreferencesCopyAppValue(Self.pathKey, Self.prefsDomain) as? String == catalog.path

        if inUse {
            let apple = try appleCatalog()
            guard let fallback = (apple["categories"] as? [[String: Any]])?.first?["representativeAssetID"] as? String
                    ?? (apple["assets"] as? [[String: Any]])?.first?["id"] as? String else {
                throw Failure("Apple’s wallpaper list is empty.")
            }
            try writeStore(Self.selecting(fallback, in: root, replacing: ids))
        }
        if inUse || oldCatalog != nil {
            do {
                if keeping.contains(where: isConverted) {
                    try writeCatalog(keeping)
                } else if overrideWasOurs {
                    try setOverride(path: nil)
                }
                try await restartAgent()
                // Checked after the only restart, right before deleting.
                guard try Self.assetIDs(in: readStore()).isDisjoint(with: ids) else {
                    throw Failure("macOS is still using this video, so it wasn’t deleted.")
                }
            } catch {
                // Put the old selection and catalog back, so the lock screen keeps working.
                if let oldCatalog {
                    try? oldCatalog.write(to: catalog, options: .atomic)
                    if overrideWasOurs { try? setOverride(path: catalog.path) }
                }
                try? writeStore(root)
                try? await restartAgent()
                throw error
            }
        }
        if !keeping.contains(where: isConverted) {
            try? FileManager.default.removeItem(at: catalog.deletingLastPathComponent())
        }
        for id in ids {
            try? FileManager.default.removeItem(at: movie(id))
            try? FileManager.default.removeItem(at: poster(id))
        }
    }

    private func isConverted(_ video: Video) -> Bool { FileManager.default.fileExists(atPath: movie(video.id).path) }

    // MARK: Catalog

    /// Apple's newest catalog: macOS ships one and also downloads one, and uses the higher version.
    private func appleCatalog() throws -> [String: Any] {
        let shipped = "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources/entries.json"
        let found = [aerials.appending(path: "manifest/entries.json"), URL(filePath: shipped)].compactMap {
            (try? Data(contentsOf: $0)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        func version(_ catalog: [String: Any]) -> Int { catalog["version"] as? Int ?? 0 }
        guard var best = found.first else { throw Failure("Couldn’t find Apple’s wallpaper list.") }
        for other in found.dropFirst() where version(other) > version(best) { best = other }
        return best
    }

    private func writeCatalog(_ videos: [Video]) throws {
        let entries = videos.filter(isConverted).map { ($0, movie($0.id), poster($0.id)) }
        try JSONSerialization.data(withJSONObject: Self.catalog(adding: entries, to: appleCatalog()), options: [.sortedKeys])
            .write(to: catalog, options: .atomic)
    }

    static func catalog(adding videos: [(video: Video, movie: URL, poster: URL)],
                        to apple: [String: Any]) throws -> [String: Any] {
        guard var assets = apple["assets"] as? [[String: Any]],
              var categories = apple["categories"] as? [[String: Any]] else {
            throw Failure("Apple’s wallpaper list has changed format, so Backdrop needs an update.")
        }
        guard let first = videos.first else { return apple }
        for (index, entry) in videos.enumerated() {
            assets.append([
                "id": entry.video.id, "accessibilityLabel": entry.video.title, "localizedNameKey": entry.video.title,
                "shotID": "BACKDROP_\(entry.video.id)", "categories": [categoryID], "subcategories": [subcategoryID],
                "includeInShuffle": false, "showInTopLevel": true, "preferredOrder": index,
                "pointsOfInterest": [String: String](),
                "previewImage": entry.poster.absoluteString, videoKey: entry.movie.absoluteString,
            ])
        }
        let shared: [String: Any] = [
            "localizedNameKey": "Backdrop", "localizedDescriptionKey": "Backdrop", "preferredOrder": 1000,
            "previewImage": first.poster.absoluteString, "representativeAssetID": first.video.id,
        ]
        let sub = shared.merging(["id": subcategoryID]) { $1 }
        categories.append(shared.merging(["id": categoryID, "subcategories": [sub]]) { $1 })
        var result = apple
        result["assets"] = assets
        result["categories"] = categories
        return result
    }

    private func setOverride(path: String?) throws {
        CFPreferencesSetAppValue(Self.pathKey, path as CFString?, Self.prefsDomain)
        CFPreferencesSetAppValue(Self.forceKey, path == nil ? nil : kCFBooleanTrue, Self.prefsDomain)
        guard CFPreferencesAppSynchronize(Self.prefsDomain) else {
            throw Failure("Couldn’t update the macOS wallpaper settings.")
        }
    }

    // MARK: Store

    /// The aerial a slot ("Desktop", "Idle" or "Linked") uses, if it uses one.
    private static func assetID(ofSlot slot: Any?) -> String? {
        let choices = ((slot as? [String: Any])?["Content"] as? [String: Any])?["Choices"] as? [[String: Any]]
        guard choices?.first?["Provider"] as? String == provider,
              let data = choices?.first?["Configuration"] as? Data,
              let config = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return config["assetID"] as? String
    }

    static func selectedID(in root: [String: Any]) -> String? {
        let all = root["AllSpacesAndDisplays"] as? [String: Any]
        return assetID(ofSlot: all?["Desktop"]) ?? assetID(ofSlot: all?["Linked"])
    }

    /// Rewrites every slot at any depth: global, per display and per space.
    private static func mapSlots(_ node: [String: Any], _ change: ([String: Any]) -> [String: Any]) -> [String: Any] {
        var node = node
        for (key, value) in node {
            guard let child = value as? [String: Any] else { continue }
            let isSlot = ["Desktop", "Idle", "Linked"].contains(key) && child["Content"] is [String: Any]
            node[key] = isSlot ? change(child) : mapSlots(child, change)
        }
        return node
    }

    static func assetIDs(in root: [String: Any]) -> Set<String> {
        var found: Set<String> = []
        _ = mapSlots(root) { slot in
            if let id = assetID(ofSlot: slot) { found.insert(id) }
            return slot
        }
        return found
    }

    /// Points slots at one aerial: all of them, or only those currently using one of `replacing`.
    static func selecting(_ id: String, in root: [String: Any], replacing: Set<String>? = nil,
                          now: Date = .now) throws -> [String: Any] {
        let choice: [String: Any] = [
            "Provider": provider, "Files": [Any](),
            "Configuration": try PropertyListSerialization.data(
                fromPropertyList: ["assetID": id], format: .binary, options: 0),
        ]
        let result = mapSlots(root) { slot in
            if let replacing {
                guard let current = assetID(ofSlot: slot), replacing.contains(current) else { return slot }
            }
            var slot = slot
            var content = slot["Content"] as? [String: Any] ?? [:]
            content["Choices"] = [choice]
            content["Shuffle"] = "$null"
            slot["Content"] = content
            slot["LastSet"] = now
            return slot
        }
        guard replacing != nil || selectedID(in: result) == id else {
            throw Failure("macOS’s wallpaper settings aren’t in the format Backdrop expects.")
        }
        return result
    }

    private func readStore() throws -> [String: Any] {
        guard let root = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: store), format: nil) as? [String: Any] else {
            throw Failure("macOS’s wallpaper settings couldn’t be read.")
        }
        return root
    }

    private func writeStore(_ root: [String: Any]) throws {
        // Keep the very first version, from before Backdrop touched anything.
        let backup = backupRoot.appending(path: "Index.before-backdrop.plist")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try Data(contentsOf: store).write(to: backup, options: .atomic)
        }
        try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
            .write(to: store, options: .atomic)
    }

    private func restartAgent() async throws {
        // SIGKILL, so the agent can't write its old in-memory settings on the way out. launchd restarts it.
        let kill = Process()
        kill.executableURL = URL(filePath: "/usr/bin/killall")
        kill.arguments = ["-KILL", "WallpaperAgent", "WallpaperAerialsExtension"]
        kill.standardError = FileHandle.nullDevice
        try kill.run()
        kill.waitUntilExit()
        try await Task.sleep(for: .seconds(3))
    }
}
