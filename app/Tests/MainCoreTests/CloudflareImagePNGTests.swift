import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import MainCore

@MainActor struct CloudflareImagePNGTests {
    private func fixture(side: Int, type: UTType = .png) throws -> Data {
        let c = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(red: 0.1, green: 0.4, blue: 0.8, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(c.makeImage())
        let raw = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(raw, type.identifier as CFString, 1, nil))
        let meta = type == .png ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: "SYNTHETIC_CLOUD_META"]] as CFDictionary : nil
        CGImageDestinationAddImage(writer, image, meta)
        #expect(CGImageDestinationFinalize(writer))
        return raw as Data
    }
    @Test func nativeAcceptsExactDimensionsReencodesAndRemovesMetadata() throws {
        let png = try fixture(side: 1024)
        let jpeg = try fixture(side: 1024, type: .jpeg)
        let wrong = try fixture(side: 16)
        let clean = try CloudflareImagePNG.sanitize(png)
        #expect(CloudflareImagePreview.raster(clean) == .png)
        #expect(clean.range(of: Data("SYNTHETIC_CLOUD_META".utf8)) == nil)
        #expect(CloudflareImagePreview.raster(try CloudflareImagePNG.sanitize(jpeg)) == .png)
        #expect(throws: CloudflareImagePreview.Issue.invalidImage) { try CloudflareImagePNG.sanitize(wrong) }
        #expect(throws: CloudflareImagePreview.Issue.invalidImage) { try CloudflareImagePNG.sanitize(Data(png.prefix(32))) }
    }
}
