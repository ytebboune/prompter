import Combine
import Foundation
import QuartzCore
import UIKit

/// Texte, vitesse et position du prompteur.
/// Il n’a aucun lien avec l’enregistreur : le fichier vidéo ne peut pas contenir ces mots.
final class TeleprompterModel: ObservableObject {
    @Published private(set) var script: String
    @Published private(set) var title: String
    @Published private(set) var activeID: UUID?
    @Published private(set) var library: [SavedScript]
    @Published private(set) var speed: Double
    @Published private(set) var fontSize: Double
    @Published private(set) var mirrored: Bool
    @Published private(set) var scrim: Double
    @Published private(set) var countdown: Bool
    @Published private(set) var scrollWithRecord: Bool
    @Published private(set) var isPlaying = false
    @Published private(set) var offset: CGFloat = 0
    @Published var textHeight: CGFloat = 1

    private var settings: PrompterSettings

    /// Charge le dernier texte, ou l’exemple du premier lancement.
    init() {
        let stored = SettingsStore.loadPrompter()
        settings = stored
        script = stored.script
        let memory = Self.openingLibrary(for: stored.script)
        library = memory
        let current = memory.first { $0.body == stored.script } ?? memory.first
        activeID = current?.id
        title = current?.title ?? ScriptLibrary.suggestedTitle(from: stored.script)
        speed = stored.speed
        fontSize = stored.fontSize
        mirrored = stored.mirrored
        scrim = stored.scrim
        countdown = stored.countdown
        scrollWithRecord = stored.scrollWithRecord
    }

    /// Avance le texte selon le temps réellement écoulé, pour rester stable si une image saute.
    func advance(_ delta: TimeInterval) {
        guard isPlaying, delta > 0 else { return }
        let limit = maxOffset
        guard limit > 0 else { return }
        offset = min(limit, offset + CGFloat(speed * delta))
        if offset >= limit { isPlaying = false }
    }

    /// Temps restant avant la dernière ligne, à la vitesse actuelle.
    var remaining: TimeInterval {
        guard speed > 0 else { return 0 }
        return Double(max(0, maxOffset - offset)) / speed
    }

    /// Lance le défilement. S’il est déjà à la fin, il repart du début.
    func play() {
        if offset >= maxOffset, maxOffset > 0 { offset = 0 }
        isPlaying = true
    }

    /// Arrête le défilement sans arrêter la vidéo.
    func pause() { isPlaying = false }

    /// Bascule lecture et pause.
    func toggle() { isPlaying ? pause() : play() }

    /// Remet la première ligne sur le repère.
    func restart() {
        offset = 0
        isPlaying = false
    }

    /// Recule ou avance d’une phrase, sans remonter tout le texte.
    func jumpSentences(_ delta: Int) {
        guard !sentenceEnds.isEmpty, delta != 0 else { return }
        let current = sentenceEnds.firstIndex { $0 > offset + 1 } ?? (sentenceEnds.count - 1)
        let target = min(max(0, current + delta), sentenceEnds.count - 1)
        let start: CGFloat = target == 0 ? 0 : sentenceEnds[target - 1] + sentenceSpacing
        offset = min(maxOffset, max(0, start))
    }

    /// Mémorise la hauteur de chaque phrase pour savoir où sauter.
    func updateSentenceLayout(_ heights: [Int: CGFloat], expected: Int, spacing: CGFloat) {
        guard expected > 0, heights.count == expected, heights.values.allSatisfy({ $0 > 1 }) else { return }
        var ends: [CGFloat] = []
        var y: CGFloat = 0
        for index in 0..<expected {
            y += heights[index] ?? 0
            ends.append(y)
            if index != expected - 1 { y += spacing }
        }
        guard !Self.close(ends, sentenceEnds) else { return }
        sentenceEnds = ends
        sentenceSpacing = spacing
        if abs(y - textHeight) > 0.5 { textHeight = y }
    }

    /// Affiche un texte déjà enregistré et le place en tête de la mémoire.
    func use(_ item: SavedScript) {
        remember(title: item.title, body: item.body, id: item.id)
    }

    /// Enregistre le titre et le texte, puis les affiche. Une entrée existante est mise à jour.
    func remember(title rawTitle: String, body rawBody: String, id: UUID?) {
        let body = String(rawBody.replacingOccurrences(of: "\u{0000}", with: "").prefix(40_000))
        var title = ScriptLibrary.cleanTitle(rawTitle)
        if title.isEmpty { title = ScriptLibrary.suggestedTitle(from: body) }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let entryID = id ?? UUID()
        var items = library
        let now = Date()
        if let index = items.firstIndex(where: { $0.id == entryID }) {
            items[index].title = title
            items[index].body = body
            items[index].updatedAt = now
        } else {
            items.insert(SavedScript(id: entryID, title: title, body: body, updatedAt: now), at: 0)
        }
        items = ScriptLibrary.sanitize(items, keeping: entryID)
        ScriptLibrary.save(items, keeping: entryID)
        library = ScriptLibrary.load()
        activeID = entryID
        self.title = library.first { $0.id == entryID }?.title ?? title
        script = body
        settings.script = script
        offset = 0
        isPlaying = false
        SettingsStore.save(settings)
    }

    /// Retire des textes de la mémoire. Celui qui est à l’écran reste affiché.
    func deleteScripts(at offsets: IndexSet) {
        let ids = Set(offsets.map { library[$0].id })
        var items = library
        items.removeAll { ids.contains($0.id) }
        if let activeID, ids.contains(activeID) { self.activeID = nil }
        ScriptLibrary.save(items, keeping: activeID)
        library = ScriptLibrary.load()
    }

    /// Au premier lancement, le texte déjà présent devient la première entrée de la mémoire.
    private static func openingLibrary(for script: String) -> [SavedScript] {
        let stored = ScriptLibrary.load()
        if !stored.isEmpty { return stored }
        let body = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return [] }
        let item = SavedScript(
            id: UUID(),
            title: ScriptLibrary.suggestedTitle(from: script),
            body: String(script.prefix(40_000)),
            updatedAt: Date()
        )
        ScriptLibrary.save([item], keeping: item.id)
        return ScriptLibrary.load()
    }

    /// Change la vitesse en pixels par seconde.
    func setSpeed(_ value: Double) {
        speed = CameraMath.clamp(value, min: 16, max: 240)
        settings.speed = speed
        SettingsStore.save(settings)
    }

    /// Change la taille des lettres.
    func setFontSize(_ value: Double) {
        fontSize = CameraMath.clamp(value, min: 22, max: 72)
        settings.fontSize = fontSize
        SettingsStore.save(settings)
    }

    /// Retourne le texte pour une vitre de prompteur.
    func setMirrored(_ value: Bool) {
        mirrored = value
        settings.mirrored = value
        SettingsStore.save(settings)
    }

    /// Règle le voile noir derrière les lignes, pour les lire sur l’image.
    func setScrim(_ value: Double) {
        scrim = CameraMath.clamp(value, min: 0, max: 0.75)
        settings.scrim = scrim
        SettingsStore.save(settings)
    }

    /// Active le décompte de trois secondes avant l’enregistrement.
    func setCountdown(_ value: Bool) {
        countdown = value
        settings.countdown = value
        SettingsStore.save(settings)
    }

    /// Démarre le texte en même temps que la prise.
    func setScrollWithRecord(_ value: Bool) {
        scrollWithRecord = value
        settings.scrollWithRecord = value
        SettingsStore.save(settings)
    }

    /// Part déjà lue, de 0 au début à 1 quand la dernière ligne est sur le repère.
    var progress: CGFloat {
        let limit = maxOffset
        guard limit > 1 else { return 0 }
        return min(1, max(0, offset / limit))
    }

    /// Distance à parcourir pour amener la dernière ligne sur le repère.
    private var maxOffset: CGFloat {
        max(0, textHeight - CGFloat(fontSize * 1.35))
    }

    private var sentenceEnds: [CGFloat] = []
    private var sentenceSpacing: CGFloat = 0

    /// Vrai si deux séries de hauteurs ne diffèrent que d’un demi-pixel.
    private static func close(_ lhs: [CGFloat], _ rhs: [CGFloat]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { abs($0 - $1) < 0.5 }
    }
}

/// Découpe un script en phrases, pour pouvoir y revenir une par une.
enum ScriptSentences {
    /// Garde la ponctuation avec la phrase. Une ligne seule compte aussi comme une phrase.
    static func split(_ script: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { sentences.append(trimmed) }
            current = ""
        }
        var index = script.startIndex
        while index < script.endIndex {
            let character = script[index]
            current.append(character)
            let next = script.index(after: index)
            if character == "\n" {
                flush()
            } else if ".!?…".contains(character) {
                let boundary = next == script.endIndex || script[next].isWhitespace
                if boundary { flush() }
            }
            index = next
        }
        flush()
        if sentences.isEmpty {
            let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { sentences = [String(trimmed.prefix(40_000))] }
        }
        return sentences
    }
}

/// Envoie le temps entre deux images à l’écran, pour faire défiler le texte.
final class FramePump: NSObject, ObservableObject {
    var onFrame: ((TimeInterval) -> Void)?
    private var link: CADisplayLink?
    private var last: CFTimeInterval?

    /// Démarre le rafraîchissement. Un second appel ne crée pas un deuxième lien.
    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Arrête le rafraîchissement quand l’écran de caméra disparaît.
    func stop() {
        link?.invalidate()
        link = nil
        last = nil
    }

    /// Mesure le temps depuis l’image précédente et le transmet.
    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let delta = min(0.05, last.map { now - $0 } ?? 0)
        last = now
        if delta > 0 { onFrame?(delta) }
    }
}
