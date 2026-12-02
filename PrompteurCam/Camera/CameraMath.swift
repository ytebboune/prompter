import CoreMedia
import Foundation

/// Réglages numériques partagés par l’interface et la caméra.
/// Aucune valeur venant de l’écran n’est appliquée sans passer par ces bornes.
enum CameraMath {

    /// Cadences affichées, dans l’ordre du menu. On ne propose que celles du format actif.
    static let standardFrameRates: [Double] = [23.976, 24, 25, 29.97, 30, 48, 50, 60]

    static let isoStops: [Float] = [
        50, 64, 80, 100, 125, 160, 200, 250, 320, 400,
        500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 6400
    ]

    static let whiteBalancePresets: [(name: String, kelvin: Float)] = [
        ("Tungstène", 3200),
        ("Fluorescent", 4300),
        ("Jour", 5600),
        ("Nuageux", 6500),
        ("Ombre", 7500)
    ]

    /// Borne un nombre fini dans un intervalle. Une valeur invalide retombe sur la borne basse.
    static func clamp<T: Comparable>(_ value: T, min lower: T, max upper: T) -> T {
        let high = max(lower, upper)
        return Swift.min(Swift.max(value, lower), high)
    }

    /// Durée d’exposition en secondes pour un angle d’obturation à une cadence donnée.
    /// 180° à 25 i/s donne 1/50 s : c’est le flou de mouvement d’une caméra cinéma.
    static func shutterSeconds(angle: Double, fps: Double) -> Double {
        let safeFPS = max(fps, 1)
        let safeAngle = clamp(angle, min: 1, max: 360)
        return (safeAngle / 360) / safeFPS
    }

    /// Angle correspondant à une durée d’exposition réelle, pour afficher ce que le capteur a pris.
    static func shutterAngle(seconds: Double, fps: Double) -> Double {
        guard seconds.isFinite, seconds > 0, fps.isFinite, fps > 0 else { return 180 }
        return clamp(seconds * fps * 360, min: 1, max: 360)
    }

    /// Libellé du type 1/50 à partir de l’angle et de la cadence.
    static func shutterSpeedLabel(angle: Double, fps: Double) -> String {
        let seconds = shutterSeconds(angle: angle, fps: fps)
        guard seconds > 0 else { return "—" }
        let denominator = max(1, Int((1 / seconds).rounded()))
        return "1/\(denominator)"
    }

    /// Angle le plus proche de 180° dont la vitesse est un multiple de la fréquence secteur.
    /// Ça évite le scintillement des lumières en 50 ou 60 Hz.
    static func flickerFreeAngle(fps: Double, mainsHz: Double) -> Double {
        guard fps > 0, mainsHz > 0 else { return 180 }
        var best = 180.0
        var bestGap = Double.greatestFiniteMagnitude
        for step in 1...8 {
            let seconds = 1 / (mainsHz * Double(step))
            let angle = shutterAngle(seconds: seconds, fps: fps)
            let gap = abs(angle - 180)
            if gap < bestGap {
                bestGap = gap
                best = angle
            }
        }
        return best
    }

    /// Durée d’une image. 23,976 et 29,97 utilisent les fractions exactes du cinéma.
    static func frameDuration(for fps: Double) -> CMTime {
        if abs(fps - 23.976) < 0.02 { return CMTime(value: 1001, timescale: 24_000) }
        if abs(fps - 29.97) < 0.02 { return CMTime(value: 1001, timescale: 30_000) }
        let scale = CMTimeScale(max(1, Int(fps.rounded())))
        return CMTime(value: 1, timescale: scale)
    }

    /// Position 0...1 d’un curseur logarithmique, pour que les ISO basses restent réglables.
    static func sliderPosition(iso: Float, minISO: Float, maxISO: Float) -> Double {
        let lower = log(Double(max(minISO, 1)))
        let upper = log(Double(max(maxISO, minISO + 1)))
        guard upper > lower else { return 0 }
        return clamp((log(Double(max(iso, 1))) - lower) / (upper - lower), min: 0, max: 1)
    }

    /// ISO correspondant à une position 0...1 sur le curseur logarithmique.
    static func iso(at position: Double, minISO: Float, maxISO: Float) -> Float {
        let lower = log(Double(max(minISO, 1)))
        let upper = log(Double(max(maxISO, minISO + 1)))
        let t = clamp(position, min: 0, max: 1)
        return Float(exp(lower + (upper - lower) * t))
    }

    /// Gain linéaire à partir d’un gain en décibels. Borné pour ne pas saturer le fichier.
    static func linearGain(fromDecibels db: Float) -> Float {
        let clamped = clamp(db, min: -24, max: 24)
        return pow(10, clamped / 20)
    }

    /// Débit H.264 / HEVC visé, en bits par seconde, selon la définition, la cadence et le palier.
    static func videoBitrate(bucket: ResolutionBucket, fps: Double, quality: QualityLevel) -> Int {
        let base: Int
        switch (bucket, quality) {
        case (.p720, .low): base = 4_000_000
        case (.p720, .medium): base = 8_000_000
        case (.p720, .high): base = 14_000_000
        case (.p720, .max): base = 24_000_000
        case (.p1080, .low): base = 8_000_000
        case (.p1080, .medium): base = 16_000_000
        case (.p1080, .high): base = 30_000_000
        case (.p1080, .max): base = 50_000_000
        case (.p2160, .low): base = 24_000_000
        case (.p2160, .medium): base = 45_000_000
        case (.p2160, .high): base = 80_000_000
        case (.p2160, .max): base = 140_000_000
        }
        let scaled = Double(base) * (clamp(fps, min: 12, max: 120) / 30)
        return Int(clamp(scaled, min: 2_000_000, max: 200_000_000))
    }

    /// Débit approximatif d’un ProRes, seulement pour prévenir de la taille du fichier.
    static func proResBitrate(width: Int, height: Int, fps: Double, codec: VideoCodecChoice) -> Int {
        let bitsPerPixel: Double
        switch codec {
        case .proResProxy: bitsPerPixel = 0.7
        case .proResLT: bitsPerPixel = 1.6
        case .proRes422: bitsPerPixel = 2.3
        case .proResHQ: bitsPerPixel = 3.5
        default: return 0
        }
        let pixels = Double(max(width, 1) * max(height, 1))
        return Int(pixels * max(fps, 1) * bitsPerPixel)
    }

    /// Mégaoctets par minute à partir d’un débit vidéo et du son.
    static func megabytesPerMinute(videoBitsPerSecond: Int) -> Int {
        let bits = Double(max(videoBitsPerSecond, 0) + 192_000) * 60
        return max(1, Int(bits / 8 / 1_000_000))
    }

    /// Code temporel heures:minutes:secondes:images à partir d’une durée.
    static func timecode(seconds: TimeInterval, fps: Double) -> String {
        let rate = max(1, fps)
        let totalFrames = max(0, Int((seconds * rate).rounded(.down)))
        let framesPerSecond = max(1, Int(rate.rounded()))
        let frames = totalFrames % framesPerSecond
        let wholeSeconds = totalFrames / framesPerSecond
        let hours = wholeSeconds / 3600
        let minutes = (wholeSeconds / 60) % 60
        let secs = wholeSeconds % 60
        return String(format: "%02d:%02d:%02d:%02d", hours, minutes, secs, frames)
    }

    /// Libellé court d’une cadence, sans zéros inutiles.
    static func fpsLabel(_ fps: Double) -> String {
        if abs(fps - 23.976) < 0.02 { return "23,98" }
        if abs(fps - 29.97) < 0.02 { return "29,97" }
        if fps.rounded() == fps { return String(Int(fps)) }
        return String(format: "%.2f", fps)
    }
}
