import XCTest
import SwiftUI
@testable import Tessera

final class InterfaceTypographyTests: XCTestCase {
    func testEveryInterfaceSizeFollowsATextStyle() {
        let expected: [(CGFloat, Font.TextStyle)] = [
            (14.5, .body), (13.5, .body), (13, .body),
            (12.5, .callout), (12, .callout),
            (11.5, .subheadline), (11, .subheadline),
            (10.5, .subheadline), (10, .subheadline), (8, .subheadline),
        ]
        for (size, style) in expected {
            XCTAssertEqual(Typo.textStyle(for: size), style, "\(size)")
        }
    }

    func testTitleSizesFollowTitleStyles() {
        let expected: [(CGFloat, Font.TextStyle)] = [
            (15, .title3), (16, .title3), (17, .title2), (18, .title2), (20, .title2),
            (22, .title), (24, .title), (26, .largeTitle), (34, .largeTitle),
        ]
        for (size, style) in expected {
            XCTAssertEqual(Typo.textStyle(for: size), style, "\(size)")
        }
    }

    func testSmallSizesRenderAtTheFloor() {
        for size: CGFloat in [7, 8, 9, 10, 10.5] {
            XCTAssertEqual(Typo.renderedSize(size), Typo.minimumSize, "\(size)")
        }
        for size: CGFloat in [11, 12.5, 18] {
            XCTAssertEqual(Typo.renderedSize(size), size, "\(size)")
        }
    }

    @MainActor
    func testSmallLabelsMeasureLikeTheFloor() {
        let floor = width(of: Text("Tags and folders").font(Typo.label(Typo.minimumSize, .medium)))
        for size: CGFloat in [8, 10] {
            XCTAssertEqual(width(of: Text("Tags and folders").font(Typo.label(size, .medium))), floor, accuracy: 0.5, "\(size)")
        }
        XCTAssertGreaterThan(width(of: Text("Tags and folders").font(Typo.label(13))), floor)
    }

    func testRowCodeSizesStayFixed() {
        for size: CGFloat in [15, 20, 24, 30] {
            XCTAssertNil(Typo.codeStyle(for: size), "\(size)")
        }
        XCTAssertEqual(Typo.codeStyle(for: 12.5), .callout)
        XCTAssertEqual(Typo.codeStyle(for: 11.5), .subheadline)
    }

    func testTitlesUseTheRoundedFace() {
        let font = NSFont(name: Typo.roundedSemibold, size: 18)
        XCTAssertNotNil(font)
        XCTAssertNotEqual(Typo.roundedSemibold, NSFont.systemFont(ofSize: 18, weight: .semibold).fontName)
    }

    @MainActor
    private func width(of text: some View) -> CGFloat {
        NSHostingView(rootView: text.fixedSize()).fittingSize.width
    }
}
