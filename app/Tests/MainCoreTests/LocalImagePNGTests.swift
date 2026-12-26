import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import MainCore

@MainActor struct LocalImagePNGTests {
    private func fixture(_ url: URL, side: Int) throws {
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.3, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: "SYNTHETIC_PRIVATE_METADATA"]] as CFDictionary)
        #expect(CGImageDestinationFinalize(writer))
    }

    @Test func acceptsOnlyAComplete512SquarePNGAndStripsMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-image-png-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let correct = root.appendingPathComponent("correct.png"), tiny = root.appendingPathComponent("tiny.png")
        try fixture(correct, side: 512); try fixture(tiny, side: 16)
        let clean = try LocalImagePNG.sanitize(correct)
        #expect(clean.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        #expect(clean.range(of: Data("SYNTHETIC_PRIVATE_METADATA".utf8)) == nil)
        #expect(throws: LocalImageIssue.invalidPNG) { try LocalImagePNG.sanitize(tiny) }
        let corrupt = root.appendingPathComponent("corrupt.png")
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: corrupt)
        #expect(throws: LocalImageIssue.invalidPNG) { try LocalImagePNG.sanitize(corrupt) }
        let link = root.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: correct)
        #expect(throws: LocalImageIssue.invalidPNG) { try LocalImagePNG.sanitize(link) }
    }
}
