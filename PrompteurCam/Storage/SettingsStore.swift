import Foundation

/// Réglages de prise de vue mémorisés sur l’appareil. Pas de compte, pas de réseau.
struct CameraSettings: Codable, Equatable {
    var lensID: String? = nil
    var resolution: ResolutionBucket = .p2160
    var fps: Double = 24
    var colorSpace: ColorSpaceChoice = .appleLog2
    var codec: VideoCodecChoice = .proRes422
    var quality: QualityLevel = .high
    var audioFormat: AudioFormatChoice = .aac
    var exposureMode: ExposureModeChoice = .auto
    var shutterAngle: Double = 180
    var iso: Float = 100
    var exposureBias: Float = 0
    var whiteBalanceMode: WhiteBalanceModeChoice = .auto
    var kelvin: Float = 5600
    var tint: Float = 0
    var focusMode: FocusModeChoice = .continuous
    var lensPosition: Float = 0.6
    var zoom: Float = 1
    var stabilization: Bool = false
    var zebras: Bool = false
    var zebraIRE: Float = 95
    var peaking: Bool = false
    var histogram: Bool = false
    var grid: Bool = true
    var audioGainDB: Float = 0
    var didMeasureOnce: Bool = false
    var didSeeTip: Bool = false
}

/// Texte et défilement du prompteur, séparés des réglages image.
struct PrompterSettings: Codable, Equatable {
    var script: String
    var speed: Double = 68
    var fontSize: Double = 34
    var mirrored: Bool = false
    var scrim: Double = 0.28
    var countdown: Bool = true
    var scrollWithRecord: Bool = true

    static let empty = PrompterSettings(script: Self.sample)

    /// Texte proposé au premier lancement pour essayer le défilement tout de suite.
    static let sample = """
    Regarde l’objectif, juste au-dessus de la ligne jaune.

    Le texte défile tout seul. Si tu perds le fil, mets pause, puis reprends.

    Ces phrases restent sur l’écran. Elles ne sont pas filmées.

    Quand l’exposition te convient, verrouille-la. L’image ne bougera plus toute seule.
    """
}

/// Lecture et écriture locales des réglages. Le JSON illisible est ignoré, jamais évalué.
enum SettingsStore {
    private static let cameraKey = "prompteur.cam.camera.v1"
    private static let prompterKey = "prompteur.cam.prompter.v1"
    private static let presetKey = "prompteur.cam.preset.v1"
    private static let maxScriptLength = 40_000

    /// Charge les réglages image. La première ouverture de cette version aligne la prise sur le pré-réglage 4K Log.
    static func loadCamera() -> CameraSettings {
        var settings = sanitize(load(CameraSettings.self, key: cameraKey) ?? CameraSettings())
        if UserDefaults.standard.integer(forKey: presetKey) < 1 {
            settings = friendPreset(settings)
            save(settings)
            LookStore.save(.teal)
            UserDefaults.standard.set(1, forKey: presetKey)
        }
        return settings
    }

    /// 4K 16:9, 24 i/s, ProRes 422, Apple Log 2, exposition et balance laissées en auto.
    static func friendPreset(_ settings: CameraSettings) -> CameraSettings {
        var copy = settings
        copy.resolution = .p2160
        copy.fps = 24
        copy.colorSpace = .appleLog2
        copy.codec = .proRes422
        copy.exposureMode = .auto
        copy.whiteBalanceMode = .auto
        copy.didMeasureOnce = true
        return copy
    }

    /// Charge le prompteur. Le premier lancement reçoit un texte d’exemple.
    static func loadPrompter() -> PrompterSettings {
        let stored = load(PrompterSettings.self, key: prompterKey) ?? .empty
        return sanitize(stored)
    }

    /// Enregistre les réglages image. Un échec d’écriture n’empêche pas de filmer.
    static func save(_ settings: CameraSettings) {
        save(sanitize(settings), key: cameraKey)
    }

    /// Enregistre le texte et la vitesse du prompteur.
    static func save(_ settings: PrompterSettings) {
        save(sanitize(settings), key: prompterKey)
    }

    /// Ramène chaque champ dans une plage sûre avant de l’utiliser ou de le stocker.
    static func sanitize(_ settings: CameraSettings) -> CameraSettings {
        var copy = settings
        if !ResolutionBucket.allCases.contains(copy.resolution) { copy.resolution = .p2160 }
        if !CameraMath.standardFrameRates.contains(where: { abs($0 - copy.fps) < 0.05 }) {
            copy.fps = 24
        }
        copy.shutterAngle = CameraMath.clamp(copy.shutterAngle, min: 1, max: 360)
        copy.iso = CameraMath.clamp(copy.iso.isFinite ? copy.iso : 100, min: 20, max: 12_800)
        copy.exposureBias = CameraMath.clamp(copy.exposureBias.isFinite ? copy.exposureBias : 0, min: -3, max: 3)
        copy.kelvin = CameraMath.clamp(copy.kelvin.isFinite ? copy.kelvin : 5600, min: 2500, max: 10_000)
        copy.tint = CameraMath.clamp(copy.tint.isFinite ? copy.tint : 0, min: -50, max: 50)
        copy.lensPosition = CameraMath.clamp(copy.lensPosition.isFinite ? copy.lensPosition : 0.6, min: 0, max: 1)
        copy.zoom = CameraMath.clamp(copy.zoom.isFinite ? copy.zoom : 1, min: 1, max: 16)
        copy.zebraIRE = CameraMath.clamp(copy.zebraIRE.isFinite ? copy.zebraIRE : 95, min: 70, max: 100)
        copy.audioGainDB = CameraMath.clamp(copy.audioGainDB.isFinite ? copy.audioGainDB : 0, min: -24, max: 24)
        copy.lensID = copy.lensID?.prefix(128).description
        return copy
    }

    /// Limite la taille du texte pour ne pas remplir la mémoire du téléphone.
    static func sanitize(_ settings: PrompterSettings) -> PrompterSettings {
        var copy = settings
        let script = String(copy.script.prefix(maxScriptLength))
        copy.script = script
        copy.speed = CameraMath.clamp(copy.speed.isFinite ? copy.speed : 68, min: 16, max: 240)
        copy.fontSize = CameraMath.clamp(copy.fontSize.isFinite ? copy.fontSize : 34, min: 22, max: 72)
        copy.scrim = CameraMath.clamp(copy.scrim.isFinite ? copy.scrim : 0.28, min: 0, max: 0.75)
        return copy
    }

    /// Décode un JSON déjà écrit par cette app. Toute autre donnée est écartée.
    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Encode et stocke. Les erreurs restent silencieuses : la prise en cours n’est pas perdue.
    private static func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// Un texte nommé, gardé sur le téléphone pour le retrouver plus tard.
struct SavedScript: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var body: String
    var updatedAt: Date
}

/// Liste des textes du prompteur. Le JSON illisible est ignoré, jamais évalué.
enum ScriptLibrary {
    private static let key = "prompteur.cam.library.v1"
    static let maxCount = 40
    static let maxTitleLength = 80
    private static let maxBodyLength = 40_000

    /// Charge la mémoire, ou une liste vide si rien n’est encore enregistré.
    static func load() -> [SavedScript] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode([SavedScript].self, from: data) else {
            return []
        }
        return sanitize(stored)
    }

    /// Enregistre la liste après l’avoir ramenée dans des limites sûres.
    static func save(_ scripts: [SavedScript], keeping id: UUID? = nil) {
        let clean = sanitize(scripts, keeping: id)
        guard let data = try? JSONEncoder().encode(clean) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// Titre court tiré de la première ligne, pour ne pas laisser une entrée sans nom.
    static func suggestedTitle(from body: String) -> String {
        let line = body
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let title = cleanTitle(line ?? "")
        return title.isEmpty ? "Sans titre" : title
    }

    /// Limite la saisie sans manger l’espace en fin de titre, encore en train d’être tapé.
    static func clipTitleInput(_ raw: String) -> String {
        let flat = raw
            .replacingOccurrences(of: "\u{0000}", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return String(flat.prefix(maxTitleLength))
    }

    /// Une seule ligne, sans caractère nul, bornée pour l’affichage et le stockage.
    static func cleanTitle(_ raw: String) -> String {
        let flat = raw
            .replacingOccurrences(of: "\u{0000}", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(maxTitleLength))
    }

    /// Écarte les doublons, les textes vides, et ce qui dépasse la taille autorisée.
    static func sanitize(_ scripts: [SavedScript], keeping id: UUID? = nil) -> [SavedScript] {
        var seen = Set<UUID>()
        var clean: [SavedScript] = []
        for item in scripts.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            guard seen.insert(item.id).inserted else { continue }
            var copy = item
            copy.body = String(copy.body.replacingOccurrences(of: "\u{0000}", with: "").prefix(maxBodyLength))
            copy.title = cleanTitle(copy.title)
            if copy.title.isEmpty { copy.title = suggestedTitle(from: copy.body) }
            if copy.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            clean.append(copy)
        }
        guard clean.count > maxCount else { return clean }
        guard let id, let kept = clean.first(where: { $0.id == id }) else {
            return Array(clean.prefix(maxCount))
        }
        var limited = clean.filter { $0.id != id }
        limited = Array(limited.prefix(maxCount - 1))
        limited.insert(kept, at: 0)
        return limited.sorted { $0.updatedAt > $1.updatedAt }
    }
}
