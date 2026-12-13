// =============================================================================
// AppIconTests.swift — The logo (AppIcon.swift): both apps' icons from one drawing
// =============================================================================

import XCTest
@testable import ExternalDisplay

final class AppIconTests: XCTestCase {

    /// Alpha at (x, y), y from the top
    private func alpha(_ image: CGImage, _ x: Int, _ y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return pixel[3]
    }

    func testTheMacIconSitsOnApplesGridWithRoomForItsShadow() throws {
        let image = try XCTUnwrap(AppIcon.image(pixels: 1024, style: .mac))
        XCTAssertEqual(image.width, 1024)
        XCTAssertEqual(image.height, 1024)
        XCTAssertEqual(alpha(image, 512, 512), 255)    // the tile
        XCTAssertEqual(alpha(image, 512, 110), 255)    // inside its top edge (824 wide from 100)
        XCTAssertEqual(alpha(image, 30, 30), 0)        // the margin around it
        XCTAssertEqual(alpha(image, 105, 105), 0)      // a squircle's corner is cut away
        XCTAssertGreaterThan(alpha(image, 512, 940), 0)   // its shadow below
    }

    func testTheWindowsIconFillsItsSquareAtEverySize() throws {
        for pixels in [16, 20, 24, 32, 40, 48, 256] {
            let image = try XCTUnwrap(AppIcon.image(pixels: pixels, style: .windows))
            XCTAssertEqual(image.width, pixels)
            XCTAssertEqual(alpha(image, pixels / 2, pixels / 2), 255, "\(pixels)")
            XCTAssertEqual(alpha(image, 0, 0), 0, "\(pixels): rounded corner")
            // A margin of 3.5 % around the tile, as Windows' own icons leave
            let margin = Int((Double(pixels) * 0.035).rounded(.up))
            XCTAssertEqual(alpha(image, pixels / 2, margin + 1), 255, "\(pixels): the tile near the edge")
            XCTAssertLessThan(alpha(image, pixels / 2, max(0, margin - 2)), 255, "\(pixels): the margin")
        }
    }

    func testTheDockGetsItWhenRunFromXcode() {
        let image = AppIcon.applicationImage()
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.size, NSSize(width: 512, height: 512))
    }
}
