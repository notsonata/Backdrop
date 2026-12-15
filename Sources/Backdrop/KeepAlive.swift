import AppKit
import ServiceManagement

/// Has launchd run Backdrop: started at login, and restarted if it crashes or is killed.
/// Without Backdrop, macOS shows the lock screen video's still frame on the desktop.
/// A normal Quit exits with 0, which launchd leaves alone.
enum KeepAlive {
    static let label = "local.backdrop"
    private static let plist = URL.libraryDirectory.appending(path: "LaunchAgents/\(label).plist")
    private static let domain = "gui/\(getuid())"

    static var isSupervised: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }

    static func configuration(executable: String) -> [String: Any] {
        ["Label": label, "ProgramArguments": [executable], "RunAtLoad": true,
         "KeepAlive": ["SuccessfulExit": false], "LimitLoadToSessionType": "Aqua", "ProcessType": "Interactive"]
    }

    static func install() throws {
        // macOS runs a freshly downloaded app from a temporary path, which launchd can't use later.
        guard let executable = Bundle.main.executablePath, executable.contains("/Applications/") else {
            throw Failure("Move Backdrop to your Applications folder and open it from there first.")
        }
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: configuration(executable: executable), format: .xml, options: 0)
            .write(to: plist, options: .atomic)
        // Earlier versions used a plain login item, which would now start a second copy.
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
    }

    static func uninstall() throws {
        if FileManager.default.fileExists(atPath: plist.path) { try FileManager.default.removeItem(at: plist) }
    }

    /// Starts the supervised copy, which then closes this one. Returns false if launchd refused.
    static func handOver() -> Bool {
        do { try install() } catch { return false }
        // Already running from a previous launch is fine, so only the second result matters.
        _ = launchctl("bootstrap", domain, plist.path)
        return launchctl("kickstart", "\(domain)/\(label)")
    }

    private static func launchctl(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
