import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit

/// Fenêtre flottante du texte, du même genre qu’une vidéo en picture in picture.
/// La caméra de cette app est relâchée : une autre app peut filmer pendant que le texte reste au-dessus.
final class PrompterWindow: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isOpen = false
    var isFloating: Bool { armed || isOpen }
    var onHold: (() async -> Void)?
    var onResume: (() -> Void)?
    var onNotice: ((String) -> Void)?

    private var model: TeleprompterModel?
    private var pip: AVPictureInPictureController?
    private var call: PrompterCallController?
    private var player: AVAudioPlayer?
    private var clock: Timer?
    private var lastTick: CFTimeInterval?
    private var armed = false
    private var attempts = 0

    /// Branche la fenêtre dès que la vue source est à l’écran. Un second appel ne recrée rien.
    func attach(source: UIView, model: TeleprompterModel) {
        self.model = model
        guard pip == nil else { return }
        guard source.window != nil, source.bounds.width > 20 else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let call = PrompterCallController(model: model)
        let content = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: source,
            contentViewController: call
        )
        let controller = AVPictureInPictureController(contentSource: content)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        self.call = call
        pip = controller
    }

    /// Ouvre la fenêtre. Le texte doit déjà défiler : l’intérieur de la fenêtre reçoit mal les touchers.
    func open() {
        guard !armed, !isOpen else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            onNotice?("Cet iPhone ne propose pas la fenêtre flottante.")
            onResume?()
            return
        }
        guard pip != nil else {
            onNotice?("La fenêtre n’est pas encore prête. Réessaie.")
            onResume?()
            return
        }
        armed = true
        attempts = 0
        tryStart()
    }

    /// Ferme la fenêtre et rend la caméra à cette app dès qu’elle est au premier plan.
    func close() {
        armed = false
        guard let pip, pip.isPictureInPictureActive else {
            finish(notice: "Fenêtre fermée.")
            return
        }
        pip.stopPictureInPicture()
    }

    /// Garde le texte en mouvement quand l’app passe derrière une autre.
    func noteBackground() {
        guard isFloating else { return }
        beginKeepAlive()
        Task { @MainActor in
            await self.onHold?()
            self.beginKeepAlive()
        }
    }

    /// Au retour dans l’app, la caméra ne reprend que si la fenêtre est fermée.
    func noteForeground() {
        guard !isFloating else { return }
        if clock != nil || player?.isPlaying == true { endKeepAlive() }
        onResume?()
    }

    /// Retente tant que le système n’accepte pas encore la fenêtre.
    private func tryStart() {
        guard armed, let pip else { return }
        if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
            return
        }
        guard attempts < 4 else {
            finish(notice: "La fenêtre n’a pas pu s’ouvrir. Réessaie dans un instant.")
            return
        }
        attempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.tryStart()
        }
    }

    /// Range le silence et prévient l’écran. La caméra reprend seulement au premier plan.
    private func finish(notice: String) {
        let wasActive = armed || isOpen
        armed = false
        isOpen = false
        endKeepAlive()
        guard wasActive else { return }
        onNotice?(notice)
        if UIApplication.shared.applicationState == .active {
            onResume?()
        }
    }

    /// Joue un silence en boucle pour que le défilement continue derrière une autre app.
    private func beginKeepAlive() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silentWav())
            player?.numberOfLoops = -1
            player?.volume = 0
        }
        player?.play()
        guard clock == nil else { return }
        lastTick = nil
        let clock = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    /// Coupe le silence et l’horloge de fond. À l’écran, le défilement habituel suffit.
    private func endKeepAlive() {
        clock?.invalidate()
        clock = nil
        lastTick = nil
        player?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// Avance le texte quand l’app n’est plus à l’écran. Au premier plan, l’autre horloge s’en charge.
    private func tick() {
        guard UIApplication.shared.applicationState != .active else { return }
        let now = CACurrentMediaTime()
        let delta = min(0.05, lastTick.map { now - $0 } ?? 0)
        lastTick = now
        guard delta > 0, let model else { return }
        model.advance(delta)
        call?.show(offset: model.offset)
    }

    /// Une seconde de silence, sans micro et sans fichier sur le disque.
    private static func silentWav() -> Data {
        let rate: UInt32 = 8_000
        let dataSize = rate * 2
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        data.append32(36 + dataSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.append32(16)
        data.append16(1)
        data.append16(1)
        data.append32(rate)
        data.append32(rate * 2)
        data.append16(2)
        data.append16(16)
        data.append(contentsOf: "data".utf8)
        data.append32(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isOpen = true
            self.onNotice?("Fenêtre ouverte. Passe sur Blackmagic Camera : le texte reste au-dessus, et cette caméra est libre.")
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            self?.finish(notice: "Fenêtre fermée.")
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.finish(notice: "La fenêtre n’a pas pu s’ouvrir. Réessaie dans un instant.")
        }
    }
}

/// Vue source invisible. Le système s’en sert comme point de départ de la fenêtre.
final class PiPSourceView: UIView {
    var onReady: ((UIView) -> Void)?
    private var didReady = false

    /// Préviens dès que la vue a une taille et une fenêtre. Avant, le système refuse la fenêtre flottante.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !didReady, bounds.width > 20, window != nil else { return }
        didReady = true
        onReady?(self)
    }
}

/// Réserve la place de la vue source dans l’écran SwiftUI.
struct PiPAnchor: UIViewRepresentable {
    var onReady: (UIView) -> Void

    func makeUIView(context: Context) -> PiPSourceView {
        let view = PiPSourceView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onReady = onReady
        return view
    }

    func updateUIView(_ uiView: PiPSourceView, context: Context) {
        uiView.onReady = onReady
    }
}

/// Contenu de la fenêtre : le texte, un repère, et le défilement déjà en cours.
final class PrompterCallController: AVPictureInPictureVideoCallViewController {
    private let model: TeleprompterModel
    private let scroll = UIScrollView()
    private let label = UILabel()
    private let guide = UIView()
    private var bag = Set<AnyCancellable>()

    init(model: TeleprompterModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 480, height: 270)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityLabel = "Prompteur"
        scroll.backgroundColor = .black
        scroll.isScrollEnabled = false
        scroll.clipsToBounds = true
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 0
        guide.backgroundColor = UIColor(red: 0.94, green: 0.71, blue: 0.16, alpha: 1)
        guide.isAccessibilityElement = false
        view.addSubview(scroll)
        scroll.addSubview(label)
        view.addSubview(guide)
        bind()
        renderText()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let guideY = view.bounds.height * 0.14
        guide.frame = CGRect(x: 16, y: guideY, width: max(0, view.bounds.width - 32), height: 3)
        layoutLabel()
        show(offset: model.offset)
    }

    /// Place le texte à la même distance que sur l’écran de l’app.
    func show(offset: CGFloat) {
        let y = max(0, offset)
        guard abs(scroll.contentOffset.y - y) > 0.5 else { return }
        scroll.contentOffset = CGPoint(x: 0, y: y)
    }

    /// Suit le texte, sa taille et le miroir sans redessiner toute l’app.
    private func bind() {
        model.$script
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.renderText() }
            .store(in: &bag)
        model.$fontSize
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.renderText() }
            .store(in: &bag)
        model.$offset
            .receive(on: DispatchQueue.main)
            .sink { [weak self] offset in self?.show(offset: offset) }
            .store(in: &bag)
        model.$mirrored
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyMirror() }
            .store(in: &bag)
    }

    /// Compose le texte en clair. Rien n’est interprété comme du code.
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

    /// Cale la largeur du texte sur la fenêtre, puis mesure sa hauteur.
    private func layoutLabel() {
        let width = max(1, scroll.bounds.width - 24)
        label.preferredMaxLayoutWidth = width
        let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let top = scroll.bounds.height * 0.14
        label.frame = CGRect(x: 12, y: top, width: width, height: max(size.height, 1))
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: label.frame.maxY + top)
    }

    /// Retourne le texte si le réglage miroir est actif, pour une vitre.
    private func applyMirror() {
        scroll.transform = CGAffineTransform(scaleX: model.mirrored ? -1 : 1, y: 1)
    }
}

private extension Data {
    /// Ajoute un entier 16 bits, octet de poids faible en premier, comme l’attend un fichier WAV.
    mutating func append16(_ value: UInt16) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    /// Ajoute un entier 32 bits, octet de poids faible en premier, comme l’attend un fichier WAV.
    mutating func append32(_ value: UInt32) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
