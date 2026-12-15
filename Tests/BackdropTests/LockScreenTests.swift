import XCTest
@testable import Backdrop

final class LockScreenTests: XCTestCase {
    private func slot() -> [String: Any] {
        ["Content": ["Choices": [["Provider": "other", "Configuration": Data(), "Files": [Any]()]],
                     "EncodedOptionValues": Data([1])], "LastUse": Date.distantPast]
    }

    private func provider(_ node: Any?) -> String? {
        let content = (node as? [String: Any])?["Content"] as? [String: Any]
        return (content?["Choices"] as? [[String: Any]])?.first?["Provider"] as? String
    }

    func testSelectingReplacesEverySlotIncludingPerSpaceOverrides() throws {
        let root: [String: Any] = [
            "AllSpacesAndDisplays": ["Desktop": slot(), "Idle": slot(), "Type": "individual"],
            "Spaces": ["S1": ["Displays": ["D1": ["Desktop": slot()]]]],
        ]
        let result = try LockScreen.selecting("ABC", in: root)
        XCTAssertEqual(LockScreen.selectedID(in: result), "ABC")
        let all = result["AllSpacesAndDisplays"] as? [String: Any]
        XCTAssertEqual(provider(all?["Idle"]), LockScreen.provider)
        XCTAssertEqual(all?["Type"] as? String, "individual")
        let space = (result["Spaces"] as? [String: Any])?["S1"] as? [String: Any]
        let display = (space?["Displays"] as? [String: Any])?["D1"] as? [String: Any]
        XCTAssertEqual(provider(display?["Desktop"]), LockScreen.provider)
    }

    func testSelectingRejectsAnUnknownStoreFormat() {
        XCTAssertThrowsError(try LockScreen.selecting("ABC", in: ["Something": ["New": 1]]))
    }

    func testReplacingOnlyTouchesSlotsUsingTheGivenVideos() throws {
        let mine = try LockScreen.selecting("MINE", in: ["AllSpacesAndDisplays": ["Desktop": slot(), "Idle": slot()]])
        var all = try XCTUnwrap(mine["AllSpacesAndDisplays"] as? [String: Any])
        all["Desktop"] = slot()  // The user picked something else for the desktop only.
        let root: [String: Any] = ["AllSpacesAndDisplays": all]
        XCTAssertEqual(LockScreen.assetIDs(in: root), ["MINE"])

        let result = try LockScreen.selecting("APPLE", in: root, replacing: ["MINE"])
        XCTAssertEqual(LockScreen.assetIDs(in: result), ["APPLE"])
        XCTAssertEqual(provider((result["AllSpacesAndDisplays"] as? [String: Any])?["Desktop"]), "other")
    }

    func testCatalogKeepsApplesEntriesAndEveryVideo() throws {
        let apple: [String: Any] = ["version": 3, "assets": [["id": "apple"]], "categories": [["id": "c"]]]
        let entries = ["one", "two"].map {
            (video: Video(id: $0, title: $0, fileName: $0), movie: URL(filePath: "/a b/\($0).mov"), poster: URL(filePath: "/p.png"))
        }
        let result = try LockScreen.catalog(adding: entries, to: apple)
        let assets = try XCTUnwrap(result["assets"] as? [[String: Any]])
        XCTAssertEqual(assets.map { $0["id"] as? String }, ["apple", "one", "two"])
        XCTAssertEqual(assets[1][LockScreen.videoKey] as? String, "file:///a%20b/one.mov")
        XCTAssertEqual(result["version"] as? Int, 3)
        XCTAssertThrowsError(try LockScreen.catalog(adding: entries, to: [:]))
    }

    func testFailedSaveLeavesLibraryUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var library = try Library(root: root)
        // A folder in the file's place makes the save fail.
        try FileManager.default.createDirectory(at: root.appending(path: "library.json/x"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try library.add(Video(id: "a", title: "a", fileName: "a.mp4")))
        XCTAssertTrue(library.state.videos.isEmpty)
    }

    func testLibraryFromBeforeKeepsRunningStillOpens() throws {
        let old = Data(#"{"videos":[],"pauseOnBattery":false,"lockID":"x"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SavedState.self, from: old).keepsRunning)
    }

    func testEncoderSizing() {
        XCTAssertEqual(AerialEncoder.passes(forDuration: 15), 8)
        XCTAssertEqual(AerialEncoder.passes(forDuration: 400), 1)
        let size = AerialEncoder.outputSize(for: CGSize(width: 7680, height: 4321))
        XCTAssertEqual(size.width, 3840)
        XCTAssertEqual(size.height % 2, 0)
    }
}
