import XCTest
import SwiftUI
@testable import Tessera

final class InterfaceContrastTests: XCTestCase {
    private let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

    func testFieldOutlineStandsOutFromTheFieldAndTheSheet() throws {
        for name in appearances {
            for behind in [Palette.surfaceHi, Palette.background, Palette.surface] {
                let ratio = try contrast(Palette.fieldBorder, behind, in: name)
                XCTAssertGreaterThanOrEqual(ratio, 3, "\(name.rawValue)")
            }
        }
    }

    func testEveryTileHueCarriesAWhiteMonogram() {
        for hue in Palette.tileHues {
            XCTAssertGreaterThanOrEqual(Self.contrast(Self.luminance(hex: hue), 1), 4.5, String(hue, radix: 16))
        }
    }

    func testTextTokensMeetTheTextRatio() throws {
        for name in appearances {
            for fill in [Palette.background, Palette.surface, Palette.surfaceHi] {
                for text in [Palette.textPrimary, Palette.textSecondary, Palette.accentInk, Palette.warning] {
                    XCTAssertGreaterThanOrEqual(try contrast(text, fill, in: name), 4.5, "\(name.rawValue)")
                }
            }
        }
    }

    private func contrast(_ a: Color, _ b: Color, in name: NSAppearance.Name) throws -> Double {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var la = 0.0, lb = 0.0
        appearance.performAsCurrentDrawingAppearance {
            la = Self.luminance(NSColor(a))
            lb = Self.luminance(NSColor(b))
        }
        return Self.contrast(la, lb)
    }

    private static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func luminance(_ color: NSColor) -> Double {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        return luminance(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }

    private static func luminance(hex: UInt32) -> Double {
        luminance(Double((hex >> 16) & 0xff) / 255, Double((hex >> 8) & 0xff) / 255, Double(hex & 0xff) / 255)
    }

    private static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}
