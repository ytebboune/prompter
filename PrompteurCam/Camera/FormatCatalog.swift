import AVFoundation
import Foundation

/// Famille de définition demandée. Le format réel est choisi parmi ceux de l’objectif.
enum ResolutionBucket: String, Codable, CaseIterable, Identifiable {
    case p720
    case p1080
    case p2160

    var id: String { rawValue }

    /// Nom affiché dans les réglages.
    var label: String {
        switch self {
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .p2160: return "4K"
        }
    }

    /// Petit côté visé, en pixels.
    var targetShortSide: Int {
        switch self {
        case .p720: return 720
        case .p1080: return 1080
        case .p2160: return 2160
        }
    }
}

/// Palier de débit pour H.264 et HEVC. Le ProRes a son propre débit, fixe.
enum QualityLevel: String, Codable, CaseIterable, Identifiable {
    case low
    case medium
    case high
    case max

    var id: String { rawValue }

    var label: String {
        switch self {
        case .low: return "Bas"
        case .medium: return "Moyen"
        case .high: return "Haut"
        case .max: return "Max"
        }
    }
}

/// Codec d’enregistrement. La disponibilité réelle dépend de l’iPhone et du format.
enum VideoCodecChoice: String, Codable, CaseIterable, Identifiable {
    case h264
    case hevc
    case proResProxy
    case proResLT
    case proRes422
    case proResHQ

    var id: String { rawValue }

    var label: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        case .proResProxy: return "ProRes Proxy"
        case .proResLT: return "ProRes LT"
        case .proRes422: return "ProRes 422"
        case .proResHQ: return "ProRes 422 HQ"
        }
    }

    var isProRes: Bool {
        switch self {
        case .proResProxy, .proResLT, .proRes422, .proResHQ: return true
        case .h264, .hevc: return false
        }
    }

    /// Valeur passée à AVAssetWriter. Nil si le SDK ne connaît pas ce codec.
    var avCodec: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        case .proResProxy: return .proRes422Proxy
        case .proResLT: return .proRes422LT
        case .proRes422: return .proRes422
        case .proResHQ: return .proRes422HQ
        }
    }
}

/// Espace couleur demandé au capteur. Tous ne sont pas sur tous les objectifs.
enum ColorSpaceChoice: String, Codable, CaseIterable, Identifiable {
    case sdr
    case p3
    case hlg
    case appleLog
    case appleLog2

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sdr: return "SDR Rec.709"
        case .p3: return "P3"
        case .hlg: return "HLG HDR"
        case .appleLog: return "Apple Log"
        case .appleLog2: return "Apple Log 2"
        }
    }

    /// Valeur AVFoundation. Apple Log 2 n’existe qu’à partir d’iOS 26 : avant, on retombe sur Apple Log.
    var avSpace: AVCaptureColorSpace {
        resolvedSpace() ?? .appleLog
    }

    /// Nil quand l’appareil ne connaît pas encore cet espace, pour ne pas le proposer à tort.
    func resolvedSpace() -> AVCaptureColorSpace? {
        switch self {
        case .sdr: return .sRGB
        case .p3: return .P3_D65
        case .hlg: return .HLG_BT2020
        case .appleLog: return .appleLog
        case .appleLog2:
            guard #available(iOS 26.0, *) else { return nil }
            return .appleLog2
        }
    }

    /// HDR ou Log : le fichier est prévu pour l’étalonnage. La visée peut, elle, montrer un rendu.
    var isLogOrHDR: Bool {
        self == .hlg || self == .appleLog || self == .appleLog2
    }

    /// Espaces de la liste que ce téléphone sait vraiment ouvrir.
    static func supported(by spaces: [AVCaptureColorSpace]) -> [ColorSpaceChoice] {
        allCases.filter { choice in
            guard let space = choice.resolvedSpace() else { return false }
            return spaces.contains(space)
        }
    }

    /// Garde la couleur demandée, sinon le Log le plus proche que ce format propose vraiment.
    static func preferred(_ requested: ColorSpaceChoice, among available: [ColorSpaceChoice]) -> ColorSpaceChoice {
        let order: [ColorSpaceChoice] = [requested, .appleLog2, .appleLog, .hlg, .p3, .sdr]
        return order.first { available.contains($0) } ?? available.first ?? .sdr
    }
}

/// Son du fichier. AAC est léger ; le PCM est le son non compressé.
enum AudioFormatChoice: String, Codable, CaseIterable, Identifiable {
    case aac
    case pcm

    var id: String { rawValue }

    var label: String {
        switch self {
        case .aac: return "AAC"
        case .pcm: return "PCM"
        }
    }
}

enum ExposureModeChoice: String, Codable, CaseIterable, Identifiable {
    case manual
    case auto

    var id: String { rawValue }
    var label: String { self == .manual ? "Manuel" : "Auto" }
}

enum WhiteBalanceModeChoice: String, Codable, CaseIterable, Identifiable {
    case locked
    case auto

    var id: String { rawValue }
    var label: String { self == .locked ? "Verrouillée" : "Auto" }
}

enum FocusModeChoice: String, Codable, CaseIterable, Identifiable {
    case continuous
    case manual

    var id: String { rawValue }
    var label: String { self == .continuous ? "Auto" : "Manuel" }
}

/// Résumé lisible d’un format capteur, sans exposer l’objet AVFoundation à l’interface.
struct FormatFacts: Identifiable {
    let format: AVCaptureDevice.Format
    let width: Int
    let height: Int
    let colorSpaces: [AVCaptureColorSpace]
    let maxFrameRate: Double

    var id: String { "\(width)x\(height)-\(maxFrameRate)-\(ObjectIdentifier(format).hashValue)" }
    var shortSide: Int { min(width, height) }
    var longSide: Int { max(width, height) }
    var aspect: Double { Double(longSide) / Double(max(shortSide, 1)) }

    /// Indique si cette cadence tient dans une plage annoncée par le format.
    func supports(fps: Double) -> Bool {
        format.videoSupportedFrameRateRanges.contains { range in
            Double(range.minFrameRate) - 0.05 <= fps && fps <= Double(range.maxFrameRate) + 0.05
        }
    }
}

/// Choisit un format réel à partir de ce que l’utilisateur a demandé.
enum FormatCatalog {

    /// Décrit les formats vidéo d’un objectif.
    static func facts(for device: AVCaptureDevice) -> [FormatFacts] {
        device.formats.compactMap { format in
            let description = format.formatDescription
            let subtype = CMFormatDescriptionGetMediaSubType(description)
            guard subtype != 0 else { return nil }
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            guard dimensions.width > 0, dimensions.height > 0 else { return nil }
            let maxRate = format.videoSupportedFrameRateRanges.map { Double($0.maxFrameRate) }.max() ?? 0
            guard maxRate > 1 else { return nil }
            return FormatFacts(
                format: format,
                width: Int(dimensions.width),
                height: Int(dimensions.height),
                colorSpaces: format.supportedColorSpaces,
                maxFrameRate: maxRate
            )
        }
    }

    /// Cadences standard réellement possibles pour un format.
    static func frameRates(for format: AVCaptureDevice.Format) -> [Double] {
        CameraMath.standardFrameRates.filter { fps in
            format.videoSupportedFrameRateRanges.contains { range in
                Double(range.minFrameRate) - 0.05 <= fps && fps <= Double(range.maxFrameRate) + 0.05
            }
        }
    }

    /// Définitions pour lesquelles il existe au moins un format à la cadence demandée.
    static func availableBuckets(_ facts: [FormatFacts], fps: Double) -> [ResolutionBucket] {
        ResolutionBucket.allCases.filter { bucket in
            facts.contains { fits($0, bucket: bucket) && $0.supports(fps: fps) }
        }
    }

    /// Retient le format le plus proche de la demande : définition, 16:9, espace couleur, cadence.
    static func choose(
        from facts: [FormatFacts],
        bucket: ResolutionBucket,
        fps: Double,
        color: AVCaptureColorSpace,
        preferTenBit422: Bool
    ) -> FormatFacts? {
        let supportingRate = facts.filter { $0.supports(fps: fps) }
        let pool = supportingRate.isEmpty ? facts : supportingRate
        let inBucket = pool.filter { fits($0, bucket: bucket) }
        let candidates = inBucket.isEmpty ? pool : inBucket
        return candidates.max { score($0, bucket: bucket, color: color, tenBit: preferTenBit422) < score($1, bucket: bucket, color: color, tenBit: preferTenBit422) }
    }

    /// Un format appartient à une famille si son petit côté est dans une fourchette autour de la cible.
    private static func fits(_ facts: FormatFacts, bucket: ResolutionBucket) -> Bool {
        let side = facts.shortSide
        switch bucket {
        case .p720: return side >= 640 && side < 1000
        case .p1080: return side >= 1000 && side < 1800
        case .p2160: return side >= 1800
        }
    }

    /// Plus le score est haut, plus le format correspond à la demande.
    private static func score(
        _ facts: FormatFacts,
        bucket: ResolutionBucket,
        color: AVCaptureColorSpace,
        tenBit: Bool
    ) -> Int {
        var value = 0
        if facts.colorSpaces.contains(color) {
            value += 10_000
        } else if color == ColorSpaceChoice.appleLog2.avSpace && facts.colorSpaces.contains(.appleLog) {
            value += 7_000
        }
        if facts.aspect > 1.7 && facts.aspect < 1.9 { value += 5_000 }
        if tenBit && isTenBit422(facts.format) { value += 2_000 }
        value -= abs(facts.shortSide - bucket.targetShortSide)
        return value
    }

    /// ProRes et Apple Log préfèrent un signal 4:2:2 10 bits quand l’objectif le propose.
    static func isTenBit422(_ format: AVCaptureDevice.Format) -> Bool {
        let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        return subtype == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
    }
}
