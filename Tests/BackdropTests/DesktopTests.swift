import XCTest
@testable import Backdrop

final class DesktopTests: XCTestCase {
    func testLegacyLibrarySettings() throws {
        let old = Data(#"{"videos":[],"desktopID":"desktop","lockID":"lock","pauseOnBattery":true}"#.utf8)
        let state = try JSONDecoder().decode(SavedState.self, from: old)
        XCTAssertEqual(state.desktopID, "desktop")
        XCTAssertEqual(state.lockID, "lock")
        XCTAssertTrue(state.pauseOnBattery)
        XCTAssertTrue(state.showsMenuBarIcon ?? true)
        XCTAssertEqual(state.desktopScaling ?? .fill, .fill)
        XCTAssertEqual(state.pauseBelowBattery ?? 20, 20)
        XCTAssertTrue(state.pauseInLowPowerMode ?? true)
        XCTAssertNil(state.pauseWhenCovered)
    }

    func testPauseRules() {
        var settings = SavedState()
        func pauses(locked: Bool = false, asleep: Bool = false, manually: Bool = false,
                    battery: Bool = false, percent: Int? = nil, lowPower: Bool = false, covered: Bool = false) -> Bool {
            settings.shouldPauseDesktop(locked: locked, asleep: asleep, manuallyPaused: manually,
                                        onBattery: battery, batteryLevel: percent, lowPowerMode: lowPower, covered: covered)
        }
        XCTAssertFalse(pauses())
        XCTAssertTrue(pauses(locked: true))
        XCTAssertTrue(pauses(asleep: true))
        XCTAssertTrue(pauses(manually: true))
        XCTAssertFalse(pauses(covered: true))
        settings.pauseWhenCovered = true
        XCTAssertTrue(pauses(covered: true))
        XCTAssertTrue(pauses(lowPower: true))
        XCTAssertTrue(pauses(battery: true, percent: 19))
        XCTAssertFalse(pauses(battery: true, percent: 20))
        XCTAssertFalse(pauses(battery: true))
        XCTAssertFalse(pauses(percent: 5))

        settings.pauseBelowBattery = 50
        XCTAssertTrue(pauses(battery: true, percent: 49))
        settings.pauseBelowBattery = 0
        settings.pauseWhenCovered = false
        settings.pauseInLowPowerMode = false
        XCTAssertFalse(pauses(battery: true, percent: 5, lowPower: true, covered: true))
        settings.pauseOnBattery = true
        XCTAssertTrue(pauses(battery: true))
    }

    func testDesktopCopyFillsNativePanelWithoutUpscaling() {
        let screen = CGSize(width: 2560, height: 1664)
        let size = AerialEncoder.desktopSize(for: CGSize(width: 3840, height: 2160), display: screen)
        XCTAssertEqual(size.width, 2960)
        XCTAssertEqual(size.height, 1664)
        XCTAssertEqual(Double(size.width) / Double(size.height), 16.0 / 9, accuracy: 0.002)
        let small = AerialEncoder.desktopSize(for: CGSize(width: 1280, height: 720), display: screen)
        XCTAssertEqual(small.width, 1280)
        XCTAssertEqual(small.height, 720)
        let rotated = AerialEncoder.desktopSize(for: CGSize(width: 3840, height: 2160),
                                                transform: CGAffineTransform(rotationAngle: .pi / 2), display: screen)
        XCTAssertEqual(rotated.width, 3840)
        XCTAssertEqual(rotated.height, 2160)
    }
}
