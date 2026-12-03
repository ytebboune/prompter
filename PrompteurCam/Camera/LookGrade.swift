import CoreImage
import CoreMedia
import Foundation
import UIKit

/// Rendu de la visée. Il ne modifie pas les images écrites dans le fichier.
enum LookChoice: String, CaseIterable, Identifiable {
    case off
    case teal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Aucun"
        case .teal: return "Teal"
        }
    }
}

/// Mémorise le rendu à part des autres réglages, pour ne pas invalider les sauvegardes déjà présentes.
enum LookStore {
    private static let key = "prompteur.cam.look.v1"

    /// Relit le rendu, ou teal si rien n’a encore été choisi.
    static func load() -> LookChoice {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let choice = LookChoice(rawValue: raw) else { return .teal }
        return choice
    }

    /// Enregistre uniquement une valeur de la liste. Une chaîne quelconque est ignorée.
    static func save(_ choice: LookChoice) {
        UserDefaults.standard.set(choice.rawValue, forKey: key)
    }
}

/// Transforme l’image de visée : ombres teal, peaux plus chaudes. Courbe écrite ici, pas une table reprise ailleurs.
final class LookRenderer {
    private let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull()
    ])
    private let displayCube: CIFilter?
    private let logCube: CIFilter?
    private let filterLock = NSLock()
    private var customCube: CIFilter?

    init() {
        displayCube = Self.makeCube(logEncoded: false)
        logCube = Self.makeCube(logEncoded: true)
    }

    /// Remplace le rendu intégré par une table déjà vérifiée. Nil revient au rendu d’origine.
    func install(_ table: CubeTable?) {
        let filter = table.flatMap { Self.filter(dimension: $0.dimension, samples: $0.samples) }
        filterLock.lock()
        customCube = filter
        filterLock.unlock()
    }

    /// Produit une petite image droite, en miroir si demandé. Nil si le tampon ne se lit pas.
    func image(from sampleBuffer: CMSampleBuffer, angle: CGFloat, mirror: Bool, logEncoded: Bool) -> UIImage? {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let source = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        let upright = Self.upright(source, angleDegrees: angle, mirror: mirror)
        let extent = upright.extent.integral
        guard extent.width > 2, extent.height > 2, extent.width.isFinite, extent.height.isFinite else { return nil }
        let scale = min(1, 640 / max(extent.width, extent.height))
        let fitted = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let frame = fitted.extent.integral
        guard frame.width > 2, frame.height > 2 else { return nil }
        filterLock.lock()
        let cube = customCube ?? (logEncoded ? logCube : displayCube)
        filterLock.unlock()
        let graded: CIImage
        if let cube {
            cube.setValue(fitted, forKey: kCIInputImageKey)
            graded = cube.outputImage?.cropped(to: frame) ?? fitted
        } else {
            graded = fitted
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let rendered = context.createCGImage(graded, from: frame, format: .RGBA8, colorSpace: space) else { return nil }
        return UIImage(cgImage: rendered)
    }

    /// Redresse l’image, garde le miroir de la caméra avant, puis la tourne d’un demi-tour.
    /// Sans ce demi-tour, la visée arrive tête en bas.
    private static func upright(_ image: CIImage, angleDegrees: CGFloat, mirror: Bool) -> CIImage {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }
        var transform = CGAffineTransform(translationX: -extent.midX, y: -extent.midY)
        transform = transform.rotated(by: -angleDegrees * .pi / 180)
        if mirror {
            transform = transform.scaledBy(x: -1, y: 1)
        }
        let turned = image.transformed(by: transform)
        let box = turned.extent
        let placed = turned.transformed(by: CGAffineTransform(translationX: -box.origin.x, y: -box.origin.y))
        return halfTurn(placed)
    }

    /// Tourne l’image déjà droite de 180° autour de son centre, puis la recale à l’origine.
    private static func halfTurn(_ image: CIImage) -> CIImage {
        let width = image.extent.width
        let height = image.extent.height
        let spin = CGAffineTransform(translationX: -width / 2, y: -height / 2)
            .concatenating(CGAffineTransform(rotationAngle: .pi))
            .concatenating(CGAffineTransform(translationX: width / 2, y: height / 2))
        let spun = image.transformed(by: spin)
        let box = spun.extent
        return spun.transformed(by: CGAffineTransform(translationX: -box.origin.x, y: -box.origin.y))
    }

    /// Cube 17³. Le rouge varie le plus vite, comme l’attend Core Image.
    private static func makeCube(logEncoded: Bool) -> CIFilter? {
        let dimension = 17
        let steps = dimension * dimension * dimension
        var samples = [Float](repeating: 0, count: steps * 4)
        var cursor = 0
        for blue in 0..<dimension {
            for green in 0..<dimension {
                for red in 0..<dimension {
                    let input = (
                        Float(red) / Float(dimension - 1),
                        Float(green) / Float(dimension - 1),
                        Float(blue) / Float(dimension - 1)
                    )
                    let output = grade(input.0, input.1, input.2, logEncoded: logEncoded)
                    samples[cursor] = output.0
                    samples[cursor + 1] = output.1
                    samples[cursor + 2] = output.2
                    samples[cursor + 3] = 1
                    cursor += 4
                }
            }
        }
        return filter(dimension: dimension, samples: samples)
    }

    /// Cube Core Image. Les échantillons sont déjà au format rouge, vert, bleu, opacité.
    private static func filter(dimension: Int, samples: [Float]) -> CIFilter? {
        guard dimension == 17 || dimension == 33 else { return nil }
        guard samples.count == dimension * dimension * dimension * 4 else { return nil }
        let data = samples.withUnsafeBytes { Data($0) }
        guard let filter = CIFilter(name: "CIColorCube") else { return nil }
        filter.setValue(dimension, forKey: "inputCubeDimension")
        filter.setValue(data, forKey: "inputCubeData")
        return filter
    }

    /// Écarte les valeurs autour du gris pour qu’un signal log reste lisible, sans être la courbe officielle d’Apple.
    private static func expand(_ value: Float) -> Float {
        let x = min(max(value, 0), 1)
        return min(max((x - 0.5) * 1.65 + 0.48, 0), 1)
    }

    /// Pousse les ombres vers le teal et les hautes lumières vers l’ambre.
    private static func grade(_ red: Float, _ green: Float, _ blue: Float, logEncoded: Bool) -> (Float, Float, Float) {
        var red = red
        var green = green
        var blue = blue
        if logEncoded {
            red = expand(red)
            green = expand(green)
            blue = expand(blue)
        }
        let luma = min(max(0.2126 * red + 0.7152 * green + 0.0722 * blue, 0), 1)
        let shadow = pow(1 - luma, 1.35)
        let highlight = pow(luma, 1.25)
        red += -0.055 * shadow + 0.065 * highlight
        green += 0.035 * shadow + 0.015 * highlight
        blue += 0.075 * shadow - 0.045 * highlight
        let saturation: Float = 1.08
        red = luma + (red - luma) * saturation
        green = luma + (green - luma) * saturation
        blue = luma + (blue - luma) * saturation
        return (min(max(red, 0), 1), min(max(green, 0), 1), min(max(blue, 0), 1))
    }
}

/// Table de couleurs déjà contrôlée : taille 17 ou 33, et un nom affichable.
struct CubeTable {
    let dimension: Int
    let samples: [Float]
    let title: String
}

/// Lit un fichier .cube. Toute ligne inattendue fait rejeter le fichier entier.
enum CubeFile {
    static let maxBytes = 1_500_000

    /// Transforme le texte du cube en échantillons. Nil si la taille, le domaine ou un nombre est invalide.
    static func parse(_ data: Data) -> CubeTable? {
        guard data.count > 0, data.count <= maxBytes, !data.contains(0) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var size = 0
        var title = "LUT"
        var sawSize = false
        var values: [Float] = []
        var lines = 0
        var rejected = false
        text.enumerateLines { raw, stop in
            lines += 1
            if lines > 40_000 { rejected = true; stop = true; return }
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { return }
            if line.hasPrefix("LUT_1D_SIZE") || (line.hasPrefix("LUT_") && !line.hasPrefix("LUT_3D_SIZE")) {
                rejected = true
                stop = true
                return
            }
            if line.hasPrefix("TITLE") {
                title = cleanTitle(line)
                return
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(separator: " ")
                guard !sawSize, parts.count == 2, let n = Int(parts[1]), n == 17 || n == 33 else {
                    rejected = true
                    stop = true
                    return
                }
                size = n
                sawSize = true
                return
            }
            if line.hasPrefix("DOMAIN_MIN") || line.hasPrefix("DOMAIN_MAX") {
                let expected: Float = line.hasPrefix("DOMAIN_MIN") ? 0 : 1
                guard domain(line, equals: expected) else { rejected = true; stop = true; return }
                return
            }
            guard sawSize else { rejected = true; stop = true; return }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 3,
                  let red = strictFloat(parts[0]),
                  let green = strictFloat(parts[1]),
                  let blue = strictFloat(parts[2]) else {
                rejected = true
                stop = true
                return
            }
            values.append(red)
            values.append(green)
            values.append(blue)
            values.append(1)
            if values.count > size * size * size * 4 { rejected = true; stop = true }
        }
        let expected = size * size * size * 4
        guard !rejected, sawSize, values.count == expected else { return nil }
        return CubeTable(dimension: size, samples: values, title: title)
    }

    /// Garde un nom court, sans séparateur de chemin ni caractère de contrôle.
    private static func cleanTitle(_ line: String) -> String {
        var name = line
        if let open = name.firstIndex(of: "\""), let close = name.lastIndex(of: "\""), open < close {
            name = String(name[name.index(after: open)..<close])
        } else {
            name = name.replacingOccurrences(of: "TITLE", with: "")
        }
        let allowed = name.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == " " || scalar == "-" || scalar == "_" || scalar == "."
        }
        let text = String(String.UnicodeScalarView(allowed))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = String(text.prefix(40))
        return clipped.isEmpty ? "LUT" : clipped
    }

    /// Le domaine doit être 0 ou 1. Un autre intervalle changerait le sens de la table.
    private static func domain(_ line: String, equals expected: Float) -> Bool {
        let parts = line.split(separator: " ")
        guard parts.count == 4 else { return false }
        for token in parts.dropFirst() {
            guard let value = strictFloat(token), abs(value - expected) < 0.001 else { return false }
        }
        return true
    }

    /// Nombre décimal simple. Les valeurs infinies ou absurdes sont refusées.
    private static func strictFloat<S: StringProtocol>(_ token: S) -> Float? {
        let text = String(token)
        guard text.count <= 32, text.unicodeScalars.allSatisfy({ scalar in
            CharacterSet(charactersIn: "0123456789.eE+-").contains(scalar)
        }) else { return nil }
        guard let value = Float(text), value.isFinite, abs(value) <= 4 else { return nil }
        return value
    }
}

/// Range la table dans l’app, sous un nom fixe. Le nom choisi par l’utilisateur ne sert jamais de chemin.
enum CubeStore {
    private static let titleKey = "prompteur.cam.cubeTitle.v1"
    private static let magic: [UInt8] = [0x50, 0x43, 0x55, 0x42]

    /// Relit la table enregistrée. Un fichier abîmé est ignoré.
    static func load() -> CubeTable? {
        guard let url = fileURL(), let data = try? Data(contentsOf: url), data.count > 8 else { return nil }
        guard Array(data.prefix(4)) == magic else { return nil }
        let dimension = data.withUnsafeBytes { raw -> Int in
            guard raw.count >= 8 else { return 0 }
            return Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        }
        guard dimension == 17 || dimension == 33 else { return nil }
        let count = dimension * dimension * dimension * 4
        let body = Data(data.dropFirst(8))
        guard body.count == count * MemoryLayout<Float>.size else { return nil }
        var samples = [Float](repeating: 0, count: count)
        samples.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            body.copyBytes(to: base, count: body.count)
        }
        guard samples.allSatisfy({ $0.isFinite && abs($0) <= 4 }) else { return nil }
        return CubeTable(dimension: dimension, samples: samples, title: cleanStoredTitle(UserDefaults.standard.string(forKey: titleKey) ?? "LUT"))
    }

    /// Écrit la table et son nom. L’échec laisse l’ancien rendu en place seulement si l’écriture n’a pas commencé.
    static func save(_ table: CubeTable) -> Bool {
        guard let url = fileURL() else { return false }
        var data = Data(magic)
        var dimension = UInt32(table.dimension).littleEndian
        data.append(Data(bytes: &dimension, count: 4))
        data.append(table.samples.withUnsafeBytes { Data($0) })
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            UserDefaults.standard.set(table.title, forKey: titleKey)
            return true
        } catch {
            return false
        }
    }

    /// Oublie la table importée.
    static func clear() {
        UserDefaults.standard.removeObject(forKey: titleKey)
        guard let url = fileURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Dossier de l’app, fichier au nom constant.
    private static func fileURL() -> URL? {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("PrompteurCam", isDirectory: true)
            .appendingPathComponent("look.cube.bin", isDirectory: false)
    }

    /// Reprend un titre déjà nettoyé, au cas où la préférence aurait été modifiée.
    private static func cleanStoredTitle(_ raw: String) -> String {
        let text = raw.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == " " || scalar == "-" || scalar == "_" || scalar == "."
        }
        let clipped = String(String.UnicodeScalarView(text).prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
        return clipped.isEmpty ? "LUT" : clipped
    }
}
