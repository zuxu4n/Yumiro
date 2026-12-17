import XCTest
import SwiftUI
@testable import PhotoStudio

/// The app icon's colour is pale, so what sits on it and what's written in it has to stay readable.
final class ColorTests: XCTestCase {
    private func rgb(_ c: Color, dark: Bool, over back: [CGFloat]) -> [CGFloat] {
        let u = UIColor(c).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        u.getRed(&r, green: &g, blue: &b, alpha: &a)
        return zip([r, g, b], back).map { $0 * a + $1 * (1 - a) }
    }

    private func contrast(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        func light(_ c: [CGFloat]) -> CGFloat {
            zip(c, [0.2126, 0.7152, 0.0722]).map { ($0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)) * $1 }.reduce(0, +)
        }
        let l = [light(a), light(b)].sorted()
        return (l[1] + 0.05) / (l[0] + 0.05)
    }

    func testTheIconsColoursAreReadable() {
        for dark in [false, true] {
            let page: [CGFloat] = dark ? [0, 0, 0] : [1, 1, 1]
            let text = rgb(.accentText, dark: dark, over: page)
            XCTAssertGreaterThan(contrast(text, page), 4.5)
            XCTAssertGreaterThan(contrast(text, rgb(.brandSoft, dark: dark, over: page)), 4.5)
            XCTAssertGreaterThan(contrast(rgb(.onBrand, dark: dark, over: page), rgb(.brand, dark: dark, over: page)), 7)
        }
        XCTAssertEqual(rgb(.accentText, dark: true, over: [0, 0, 0])[0], 0xAD / 255, accuracy: 0.005, "dark mode uses the icon's colour itself")
    }
}
