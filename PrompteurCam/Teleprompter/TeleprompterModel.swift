import Combine
import Foundation
import QuartzCore
import UIKit

/// Texte, vitesse et position du prompteur.
/// Il n’a aucun lien avec l’enregistreur : le fichier vidéo ne peut pas contenir ces mots.
final class TeleprompterModel: ObservableObject {
    @Published private(set) var script: String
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

    /// Remplace le texte et le mémorise. La longueur est bornée.
    func updateScript(_ value: String) {
        script = String(value.prefix(40_000))
        settings.script = script
        offset = 0
        isPlaying = false
        SettingsStore.save(settings)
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

    /// Distance à parcourir pour amener la dernière ligne sur le repère.
    private var maxOffset: CGFloat {
        max(0, textHeight - CGFloat(fontSize * 1.35))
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
