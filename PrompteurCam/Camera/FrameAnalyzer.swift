import CoreGraphics
import CoreVideo
import Foundation

/// Résultat d’une analyse légère du capteur. Sert aux zébras, au peaking et à l’histogramme.
/// Ces aides restent à l’écran : elles ne sont pas écrites dans le fichier.
struct FrameAnalysis {
    var histogram: [Float]
    var zebras: CGImage?
    var peaking: CGImage?
}

/// Lit seulement la luminance, et seulement un pixel sur plusieurs.
/// On n’analyse jamais l’image 4K entière : ça viderait la batterie sans aider le cadrage.
enum FrameAnalyzer {

    /// Produit histogramme, zébras et peaking. Retourne nil si le format de pixels est inconnu.
    static func analyze(
        _ buffer: CVPixelBuffer,
        zebras: Bool,
        zebraIRE: Float,
        peaking: Bool
    ) -> FrameAnalysis? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let depth = lumaDepth(for: format)
        guard depth != .unsupported else { return nil }
        guard CVPixelBufferGetPlaneCount(buffer) >= 1 else { return nil }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let bytesPerPixel = depth == .ten ? 2 : 1
        guard width > 8, height > 8, bytesPerRow >= width * bytesPerPixel else { return nil }

        let columns = 160
        let rows = max(8, columns * height / width)
        let stepX = max(1, width / columns)
        let stepY = max(1, height / rows)
        let sampleWidth = width / stepX
        let sampleHeight = height / stepY
        guard sampleWidth > 0, sampleHeight > 0 else { return nil }

        var bins = [Int](repeating: 0, count: 32)
        var luma = [UInt8](repeating: 0, count: sampleWidth * sampleHeight)
        let fullRange = isFullRange(format)
        let threshold = lumaThreshold(ire: zebraIRE, fullRange: fullRange)

        for row in 0..<sampleHeight {
            let y = min(height - 1, row * stepY)
            for column in 0..<sampleWidth {
                let x = min(width - 1, column * stepX)
                let value = readLuma(
                    base: base,
                    x: x,
                    y: y,
                    bytesPerRow: bytesPerRow,
                    depth: depth
                )
                luma[row * sampleWidth + column] = value
                bins[Int(value) * 32 / 256] += 1
            }
        }

        let peak = max(bins.max() ?? 1, 1)
        let histogram = bins.map { Float($0) / Float(peak) }
        let zebraImage = zebras ? paint(width: sampleWidth, height: sampleHeight, luma: luma) { value, x, y in
            guard value >= threshold else { return (0, 0, 0, 0) }
            let stripe = (x + y).isMultiple(of: 6) || (x + y) % 6 < 3
            return stripe ? (255, 214, 10, 210) : (0, 0, 0, 0)
        } : nil
        let peakingImage = peaking ? paint(width: sampleWidth, height: sampleHeight, luma: luma) { _, x, y in
            guard x + 1 < sampleWidth, y + 1 < sampleHeight else { return (0, 0, 0, 0) }
            let center = Int(luma[y * sampleWidth + x])
            let dx = abs(center - Int(luma[y * sampleWidth + x + 1]))
            let dy = abs(center - Int(luma[(y + 1) * sampleWidth + x]))
            return (dx + dy) > 48 ? (80, 255, 120, 200) : (0, 0, 0, 0)
        } : nil

        return FrameAnalysis(histogram: histogram, zebras: zebraImage, peaking: peakingImage)
    }

    private enum LumaDepth {
        case eight
        case ten
        case unsupported
    }

    /// Reconnaît les formats YUV que l’iPhone délivre vraiment. Le reste est ignoré.
    private static func lumaDepth(for format: OSType) -> LumaDepth {
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return .eight
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange:
            return .ten
        default:
            return .unsupported
        }
    }

    /// Les formats « full range » utilisent 0...255. Les autres réservent le noir et le blanc.
    private static func isFullRange(_ format: OSType) -> Bool {
        format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }

    /// Convertit un seuil en IRE vers la valeur de luminance du format.
    private static func lumaThreshold(ire: Float, fullRange: Bool) -> UInt8 {
        let clamped = CameraMath.clamp(ire, min: 70, max: 100) / 100
        if fullRange { return UInt8(clamped * 255) }
        return UInt8(16 + clamped * (235 - 16))
    }

    /// Lit un pixel de luminance. Le 10 bits est ramené sur 8 bits pour l’affichage des outils.
    private static func readLuma(
        base: UnsafeMutableRawPointer,
        x: Int,
        y: Int,
        bytesPerRow: Int,
        depth: LumaDepth
    ) -> UInt8 {
        switch depth {
        case .eight:
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            return row[x]
        case .ten:
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
            let sample = UInt32(UInt16(littleEndian: row[x])) >> 6
            return UInt8(min(255, sample >> 2))
        case .unsupported:
            return 0
        }
    }

    /// Dessine une petite image RGBA. Le rouge, le vert et le bleu sont déjà pré-multipliés.
    private static func paint(
        width: Int,
        height: Int,
        luma: [UInt8],
        pixel: (UInt8, Int, Int) -> (UInt8, UInt8, UInt8, UInt8)
    ) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let sample = luma[y * width + x]
                let (red, green, blue, alpha) = pixel(sample, x, y)
                let index = (y * width + x) * 4
                let factor = Int(alpha)
                bytes[index] = UInt8(Int(red) * factor / 255)
                bytes[index + 1] = UInt8(Int(green) * factor / 255)
                bytes[index + 2] = UInt8(Int(blue) * factor / 255)
                bytes[index + 3] = alpha
            }
        }
        return image(rgba: bytes, width: width, height: height)
    }

    /// Emballe des octets RGBA dans une image. Le tampon est copié par le fournisseur de données.
    private static func image(rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
