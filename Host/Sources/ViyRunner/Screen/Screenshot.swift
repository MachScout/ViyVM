import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ViyProtocol

/// Cuts and shrinks a full frame.
struct ScreenshotLayout: Equatable {
    var region: CGRect
    var width: Int
    var height: Int
    /// Pixels of the picture for a point.
    var scale: Double
    /// Pixels of the frame for a point.
    private var density: Int

    init(_ request: ScreenshotRequest, screenWidth: Int, screenHeight: Int, density: Int = 1) throws {
        self.density = density
        let screen = CGRect(x: 0, y: 0, width: screenWidth, height: screenHeight)
        if let r = request.region {
            guard [r.x, r.y, r.width, r.height].allSatisfy(\.isFinite), r.width > 0, r.height > 0 else { throw ViyError(.badRequest, "The region is empty.") }
            region = CGRect(x: r.x, y: r.y, width: r.width, height: r.height).integral.intersection(screen)
            guard region.width >= 1, region.height >= 1 else { throw ViyError(.badRequest, "The region is outside the \(screenWidth)×\(screenHeight) screen.") }
        } else { region = screen }
        if let m = request.maxWidth, m < 16 { throw ViyError(.badRequest, "maxWidth must be at least 16.") }
        let full = Double(region.width)
        let most = request.full == true ? Double(density) : 1
        scale = min(most, request.maxWidth.map { Double($0) / full } ?? most)
        width = max(1, Int((region.width * scale).rounded())); height = max(1, Int((region.height * scale).rounded()))
    }

    private func failed() -> ViyError { ViyError(.captureFailed, "Can't make the picture.") }

    func picture(_ frame: CGImage) throws -> CGImage {
        let d = CGFloat(density)
        guard var image = frame.cropping(to: CGRect(x: region.minX * d, y: region.minY * d, width: region.width * d, height: region.height * d)) else { throw failed() }
        if image.width != width || image.height != height {
            guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failed() }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let small = c.makeImage() else { throw failed() }
            image = small
        }
        return image
    }

    func png(_ frame: CGImage) throws -> Data {
        let image = try picture(frame)
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw failed() }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw failed() }
        return data as Data
    }
}
