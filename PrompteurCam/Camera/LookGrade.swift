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
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let displayCube: CIFilter?
    private let logCube: CIFilter?

    init() {
        displayCube = Self.makeCube(logEncoded: false)
        logCube = Self.makeCube(logEncoded: true)
    }

    /// Produit une petite image droite, en miroir si demandé. Nil si le tampon ne se lit pas.
    func image(from sampleBuffer: CMSampleBuffer, angle: CGFloat, mirror: Bool, logEncoded: Bool) -> UIImage? {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let source = CIImage(cvPixelBuffer: buffer)
        let upright = Self.upright(source, angleDegrees: angle, mirror: mirror)
        let extent = upright.extent.integral
        guard extent.width > 2, extent.height > 2, extent.width.isFinite, extent.height.isFinite else { return nil }
        let scale = min(1, 960 / max(extent.width, extent.height))
        let fitted = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let frame = fitted.extent.integral
        guard frame.width > 2, frame.height > 2 else { return nil }
        let graded: CIImage
        if let cube = logEncoded ? logCube : displayCube {
            cube.setValue(fitted, forKey: kCIInputImageKey)
            graded = cube.outputImage?.cropped(to: frame) ?? fitted
        } else {
            graded = fitted
        }
        guard let rendered = context.createCGImage(graded, from: frame) else { return nil }
        return UIImage(cgImage: rendered)
    }

    /// Tourne comme la visée système (sens horaire), puis retourne gauche-droite si c’est la caméra avant.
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
        return turned.transformed(by: CGAffineTransform(translationX: -box.origin.x, y: -box.origin.y))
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
