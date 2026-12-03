import AVKit
import Combine
import SwiftUI
import UIKit

/// Nom exact du raccourci qui contient l’action Start Record de Blackmagic Camera.
enum RecordCue {
    static let shortcutName = "Prompteur Enregistrer"

    /// Ouvre ce raccourci. Le nom est fixe : rien de saisi n’entre dans l’adresse.
    static func open() {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "run-shortcut"
        parts.queryItems = [URLQueryItem(name: "name", value: shortcutName)]
        guard let url = parts.url else { return }
        UIApplication.shared.open(url)
    }
}

/// Délai, en secondes, entre l’ordre d’enregistrement et le départ du texte.
enum CueDelay {
    private static let key = "prompteur.seul.delai.v1"
    static let choices = [1, 2, 3, 5]

    /// Relit le délai, ou 3 secondes si rien n’a été choisi.
    static func load() -> Int {
        let stored = UserDefaults.standard.integer(forKey: key)
        return choices.contains(stored) ? stored : 3
    }

    /// Mémorise un délai parmi ceux proposés. Toute autre valeur est ignorée.
    static func save(_ value: Int) {
        guard choices.contains(value) else { return }
        UserDefaults.standard.set(value, forKey: key)
    }
}

/// Fenêtre flottante du texte. Elle n’ouvre ni la caméra ni le micro.
final class FloatWindow: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isOpen = false
    @Published private(set) var isReady = false
    @Published private(set) var badge = ""
    @Published private(set) var isReading = false
    var onNotice: ((String) -> Void)?

    private var model: TeleprompterModel?
    private var pip: AVPictureInPictureController?
    private var call: CueCallController?
    private var clock: Timer?
    private var lastTick: CFTimeInterval?
    private var attempts = 0
    private var wantsOpen = false
    private var phase: Phase = .idle
    private var remaining = 0.0
    private var shownSecond = -1
    private var delay = CueDelay.load()
    private var pipOffset: CGFloat = 0
    private var reading = false

    private enum Phase {
        case idle
        case waiting
        case counting
        case rolling
    }

    /// Prépare la fenêtre dès que la vue source est affichée.
    func attach(source: UIView, model: TeleprompterModel) {
        self.model = model
        guard pip == nil else { return }
        guard source.window != nil, source.bounds.width > 20 else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let call = CueCallController(model: model)
        let content = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: source,
            contentViewController: call
        )
        let controller = AVPictureInPictureController(contentSource: content)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        self.call = call
        pip = controller
        isReady = true
    }

    /// Ouvre la fenêtre, texte au début, en attente du départ.
    func arm() {
        delay = CueDelay.load()
        pipOffset = 0
        model?.restart()
        call?.show(offset: 0)
        phase = .waiting
        setBadge("Prêt")
        wantsOpen = true
        attempts = 0
        tryStart()
        startClock()
    }

    /// Lance le décompte, puis le raccourci qui démarre l’enregistrement.
    func launch() {
        guard isOpen else {
            onNotice?("Ouvre d’abord la fenêtre, attends qu’elle flotte, puis lance.")
            return
        }
        guard phase == .waiting || phase == .idle else { return }
        beginCountdown()
        RecordCue.open()
    }

    /// Si tu passes sur Blackmagic sans le bouton, le décompte part à ce moment-là.
    func noteBackground() {
        guard phase == .waiting else { return }
        beginCountdown()
    }

    /// Aligne la fenêtre sur la position du texte à l’écran, après un saut ou un retour au début.
    func matchScreen() {
        guard let model else { return }
        let limit = call?.scrollLimit() ?? 0
        pipOffset = model.progress * limit
        call?.show(offset: pipOffset)
    }

    /// La pause et la lecture de l’écran valent aussi pour la fenêtre.
    /// La fin du texte à l’écran ne doit pas couper la fenêtre : son texte est plus long.
    func followPlayback(_ playing: Bool) {
        reading = playing
        isReading = playing
    }

    /// Ferme la fenêtre et arrête le texte.
    func close() {
        wantsOpen = false
        phase = .idle
        pipOffset = 0
        reading = false
        isReading = false
        setBadge("")
        model?.pause()
        stopClock()
        guard let pip, pip.isPictureInPictureActive else {
            isOpen = false
            return
        }
        pip.stopPictureInPicture()
    }

    /// Démarre le compte à rebours affiché dans la fenêtre.
    private func beginCountdown() {
        delay = CueDelay.load()
        remaining = Double(delay)
        shownSecond = -1
        pipOffset = 0
        call?.show(offset: 0)
        phase = .counting
        revealSecond()
        startClock()
    }

    /// Essaie d’ouvrir la fenêtre tant que le système n’est pas prêt.
    private func tryStart() {
        guard wantsOpen, let pip else { return }
        if pip.isPictureInPictureActive { return }
        if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
            return
        }
        guard attempts < 4 else {
            wantsOpen = false
            onNotice?("La fenêtre n’a pas pu s’ouvrir. Réessaie dans un instant.")
            return
        }
        attempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.tryStart()
        }
    }

    /// Horloge unique : le décompte, puis le défilement quand l’app est derrière.
    private func startClock() {
        guard clock == nil else { return }
        lastTick = nil
        let clock = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    /// Arrête l’horloge. À l’écran, le défilement habituel suffit.
    private func stopClock() {
        clock?.invalidate()
        clock = nil
        lastTick = nil
    }

    /// Avance le décompte, puis tout le texte de la fenêtre, jusqu’à sa dernière ligne.
    private func tick() {
        let now = CACurrentMediaTime()
        let delta = min(0.05, lastTick.map { now - $0 } ?? 0)
        lastTick = now
        guard delta > 0 else { return }
        switch phase {
        case .counting:
            remaining -= delta
            revealSecond()
            if remaining <= 0 {
                phase = .rolling
                reading = true
                isReading = true
                setBadge("")
                model?.play()
            }
        case .rolling:
            guard reading, let model, let limit = call?.scrollLimit() else { return }
            let step = CGFloat(model.speed * delta)
            pipOffset = min(limit, pipOffset + step)
            call?.show(offset: pipOffset)
        case .idle, .waiting:
            break
        }
    }

    /// Affiche la seconde entière, sans rafraîchir à chaque image.
    private func revealSecond() {
        let second = max(1, Int(ceil(remaining)))
        guard second != shownSecond else { return }
        shownSecond = second
        setBadge("\(second)")
    }

    /// Pose le même repère sur l’écran et dans la fenêtre.
    private func setBadge(_ text: String) {
        badge = text
        call?.showCue(text.isEmpty ? nil : text)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isOpen = true
            self.onNotice?("Fenêtre prête. Touche Lancer la prise, ou passe sur Blackmagic Camera.")
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isOpen = false
            self.phase = .idle
            self.pipOffset = 0
            self.reading = false
            self.isReading = false
            self.setBadge("")
            self.model?.pause()
            self.stopClock()
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.wantsOpen = false
            self.isOpen = false
            self.onNotice?("La fenêtre n’a pas pu s’ouvrir. Réessaie dans un instant.")
        }
    }
}

/// Vue source invisible, point de départ de la fenêtre flottante.
final class CueSourceView: UIView {
    var onReady: ((UIView) -> Void)?
    private var didReady = false

    /// Préviens dès que la vue a une taille. Avant, le système refuse la fenêtre.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !didReady, bounds.width > 20, window != nil else { return }
        didReady = true
        onReady?(self)
    }
}

/// Place la vue source dans l’écran.
struct CueAnchor: UIViewRepresentable {
    var onReady: (UIView) -> Void

    func makeUIView(context: Context) -> CueSourceView {
        let view = CueSourceView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onReady = onReady
        return view
    }

    func updateUIView(_ uiView: CueSourceView, context: Context) {
        uiView.onReady = onReady
    }
}

/// Texte de la fenêtre, avec le chiffre du décompte par-dessus.
final class CueCallController: AVPictureInPictureVideoCallViewController {
    private let model: TeleprompterModel
    private let scroll = UIScrollView()
    private let label = UILabel()
    private let guide = UIView()
    private let cue = UILabel()
    private var bag = Set<AnyCancellable>()
    private var placedOffset: CGFloat = 0

    init(model: TeleprompterModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        requestLargestSize()
    }

    required init?(coder: NSCoder) { nil }

    /// Cadre horizontal : iOS donne alors toute la largeur permise. Un cadre haut restait étroit.
    private func requestLargestSize() {
        preferredContentSize = CGSize(width: 1920, height: 1080)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        requestLargestSize()
        view.backgroundColor = .black
        view.accessibilityLabel = "Prompteur"
        scroll.backgroundColor = .black
        scroll.isScrollEnabled = false
        scroll.clipsToBounds = true
        scroll.contentInsetAdjustmentBehavior = .never
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 0
        guide.backgroundColor = UIColor(red: 0.94, green: 0.71, blue: 0.16, alpha: 1)
        cue.textColor = UIColor(red: 0.94, green: 0.71, blue: 0.16, alpha: 1)
        cue.textAlignment = .center
        cue.font = .systemFont(ofSize: 72, weight: .bold)
        cue.isHidden = true
        view.addSubview(scroll)
        scroll.addSubview(label)
        view.addSubview(guide)
        view.addSubview(cue)
        bind()
        renderText()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let guideY = view.bounds.height * 0.14
        guide.frame = CGRect(x: 16, y: guideY, width: max(0, view.bounds.width - 32), height: 3)
        cue.frame = view.bounds
        layoutLabel()
        applyOffset()
    }

    /// Affiche le décompte, ou le retire pour laisser lire le texte.
    func showCue(_ text: String?) {
        cue.text = text
        cue.isHidden = text == nil
    }

    /// Distance pour poser la dernière ligne sur le repère, avec une ligne de marge.
    func scrollLimit() -> CGFloat? {
        guard label.frame.height > 1, scroll.bounds.height > 1 else { return nil }
        let guideY = scroll.bounds.height * 0.14
        return label.frame.maxY - guideY + model.fontSize * 1.6
    }

    /// Amène le texte à la distance déjà parcourue dans cette fenêtre, pas celle de l’écran.
    func show(offset: CGFloat) {
        placedOffset = max(0, offset)
        applyOffset()
    }

    /// Repose le décalage après un changement de taille de la fenêtre.
    private func applyOffset() {
        let y = min(placedOffset, scrollLimit() ?? placedOffset)
        guard abs(scroll.contentOffset.y - y) > 0.5 else { return }
        scroll.contentOffset = CGPoint(x: 0, y: y)
    }

    /// Suit le texte sans redessiner le reste.
    private func bind() {
        model.$script
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.renderText() }
            .store(in: &bag)
        model.$fontSize
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.renderText() }
            .store(in: &bag)
        model.$mirrored
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMirror() }
            .store(in: &bag)
    }

    /// Pose le texte en clair. Rien n’est interprété comme du code.
    private func renderText() {
        let body = model.script.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = body.isEmpty ? "Ouvre Textes pour coller ton script." : body
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = model.fontSize * 0.22
        label.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: UIFont.systemFont(ofSize: model.fontSize, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: style
            ]
        )
        applyMirror()
        view.setNeedsLayout()
    }

    /// Cale la largeur du texte. Le contenu est assez haut pour que la dernière ligne atteigne le repère.
    private func layoutLabel() {
        let width = max(1, scroll.bounds.width - 24)
        label.preferredMaxLayoutWidth = width
        let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let guideY = scroll.bounds.height * 0.14
        label.frame = CGRect(x: 12, y: guideY, width: width, height: max(size.height, 1))
        let limit = scrollLimit() ?? 0
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: scroll.bounds.height + limit)
    }

    /// Retourne le texte si le miroir de vitre est actif.
    private func applyMirror() {
        scroll.transform = CGAffineTransform(scaleX: model.mirrored ? -1 : 1, y: 1)
    }
}
