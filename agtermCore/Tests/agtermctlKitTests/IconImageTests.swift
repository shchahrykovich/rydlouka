#if os(macOS)
import CoreGraphics
import Foundation
import IconImage
import ImageIO
import Testing
import agtermCore
@testable import agtermctlKit

struct IconImageTests {
    /// Noise, which PNG cannot compress, so that the size in bytes matters too.
    private func png(_ width: Int, _ height: Int, noise: Bool = false) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if noise, let pixels = context.data?.assumingMemoryBound(to: UInt8.self) {
            var value: UInt32 = 1
            for index in 0 ..< width * height * 4 {
                value = value &* 1_664_525 &+ 1_013_904_223
                pixels[index] = index % 4 == 3 ? 255 : UInt8(truncatingIfNeeded: value >> 16)
            }
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func fitted(_ data: Data) -> Data {
        IconImage.fitted(data, maxPixels: RowIconFormat.maxPixels, maxBytes: RowIconFormat.maxBytes)
    }

    private func size(_ data: Data) -> [Int] {
        let bytes = [UInt8](data)
        return [bytes[16..<20], bytes[20..<24]].map { $0.reduce(0) { $0 << 8 | Int($1) } }
    }

    @Test func aLargePNGIsScaledDownUntilItFits() throws {
        let large = fitted(try png(1024, 512))
        #expect(size(large) == [512, 256])
        #expect((try? RowIconFormat.detect(large).get()) == .png)

        let heavy = try png(400, 400, noise: true)
        #expect(heavy.count > RowIconFormat.maxBytes)
        #expect((try? RowIconFormat.detect(fitted(heavy)).get()) == .png)
    }

    @Test func everythingElseIsLeftAsItIs() throws {
        let small = try png(64, 64)
        #expect(fitted(small) == small)
        for data in [Data("<svg/>".utf8), Data("no image".utf8), Data()] { #expect(fitted(data) == data) }
    }

    @Test func theCommandSendsTheScaledImage() throws {
        let image = try png(1024, 1024)
        let options = try IconRequestOptions.parse(["set", "-"])
        let sent = try #require(try options.args(stdin: { image }).iconData.flatMap { Data(base64Encoded: $0) })
        #expect(size(sent) == [512, 512])
    }
}
#endif
