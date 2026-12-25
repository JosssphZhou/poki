import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class AttachmentThumbnailTests: XCTestCase {
    func testDifferentImagesWithTheSameSampledBytesKeepTheirOwnThumbnails() async throws {
        func png(_ color: UIColor) throws -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32), format: format).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            }.pngData())
        }
        var red = try png(.red), blue = try png(.blue)
        let size = max(red.count, blue.count) + 64
        red.append(Data(repeating: 0, count: size - red.count))
        blue.append(Data(repeating: 0, count: size - blue.count))
        XCTAssertEqual(red.count, blue.count)
        XCTAssertEqual(red.prefix(32), blue.prefix(32))
        XCTAssertEqual(red.suffix(32), blue.suffix(32))
        XCTAssertNotEqual(red, blue)
        XCTAssertNotNil(UIImage(data: red))
        XCTAssertNotNil(UIImage(data: blue))

        let host = TestWindowHost()
        defer { host.hide() }
        func show(_ data: Data) throws -> UIWindow {
            try host.show(AttachmentThumb(data: data, side: 120)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white), style: .light, frame: CGRect(x: 0, y: 0, width: 240, height: 240),
                          accessibilityEnabled: false)
        }
        func isColor(_ window: UIWindow, blue: Bool) -> Bool {
            let image = TestWindowHost.renderImage(of: window)
            guard let cg = image.cgImage else { return false }
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
                context.draw(cg, in: CGRect(x: -cg.width / 2, y: -cg.height / 2, width: cg.width, height: cg.height))
            }
            return blue ? Int(pixel[2]) > Int(pixel[0]) + 100 : Int(pixel[0]) > Int(pixel[2]) + 100
        }
        let first = try show(red)
        await TestWindowHost.settleAsync { isColor(first, blue: false) }
        XCTAssertTrue(isColor(first, blue: false), "The first image must finish decoding before testing cache reuse")
        let second = try show(blue)
        await TestWindowHost.settleAsync { isColor(second, blue: true) }
        let attachment = XCTAttachment(image: TestWindowHost.renderImage(of: second))
        attachment.name = "Blue attachment after cached red image"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(isColor(second, blue: true), "A different attachment must not display the previous image's cached thumbnail")
    }
}
