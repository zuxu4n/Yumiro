import XCTest
import UIKit
@testable import PhotoStudio

final class IconTests: XCTestCase {
    /// A missing picture would leave an empty button and no error.
    func testIconsAreInTheApp() {
        let parts = ["face", "jaw", "nose", "eyes", "mouth", "eyebrows", "skin", "teeth", "brighten", "hair", "lipstick", "blush", "eyeliner"]
        let names = ["enhance", "adjust", "smooth", "retouch", "makeup", "face", "body", "warp", "remove", "background",
                     "body.waist", "body.legs", "body.taller", "close", "undo", "redo", "reset", "save", "compare", "fit", "done.small",
                     "done.round", "none", "info", "lock", "heart", "photo", "video", "camera", "switch", "play", "pause"] + parts.map { "part." + $0 }
        for name in names {
            if let symbol = StudioIcon.apple[name] {
                XCTAssertNotNil(UIImage(systemName: symbol), "\(name): \(symbol)")
                XCTAssertNil(UIImage(named: "icon.\(name).line"), "\(name) has a drawing the app doesn't show")
            } else {
                XCTAssertNotNil(UIImage(named: "icon.\(name).line"), name)
            }
            XCTAssertNil(UIImage(named: "icon.\(name).tint"), "\(name) has a tint the app doesn't draw")
        }
        XCTAssertEqual(Set(StudioIcon.apple.keys).subtracting(names), [], "no one uses these")
        for name in StudioIcon.tinted {
            XCTAssertNil(StudioIcon.apple[name], "\(name): Adjust keeps its own drawings")
            XCTAssertNotNil(UIImage(named: "icon.\(name).line"), name)
            XCTAssertNotNil(UIImage(named: "icon.\(name).tint"), name)
        }
    }

    /// Adjust keeps the drawings it had (the user, 2026-12-16).
    func testAdjustToolsShowTheirOwnDrawings() {
        for tool in AdjustTool.allCases { XCTAssertTrue(StudioIcon.tinted.contains(tool.icon), tool.rawValue) }
    }
}
