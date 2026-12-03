import SwiftUI

/// Écran unique : visée, réglages de caméra, prompteur et enregistrement.
struct CameraScreen: View {
    @StateObject private var camera = CameraController()
    @StateObject private var prompter = TeleprompterModel()
    @StateObject private var pump = FramePump()
    @StateObject private var window = PrompterWindow()
    @Environment(\.scenePhase) private var scenePhase

    @State private var panel: Panel?
    @State private var sheet: ToolSheet?
    @State private var countdown: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var pinchBase: Float?

    /// Panneau ouvert depuis une pastille.
    enum Panel {
        case shutter
        case iso
        case whiteBalance
        case audio
        case focus
    }

    /// Une seule feuille à la fois. Plusieurs feuilles sur le même écran n’en ouvrent parfois aucune.
    private enum ToolSheet: Identifiable {
        case script
        case settings
        case review(URL)

        var id: String {
            switch self {
            case .script: return "script"
            case .settings: return "settings"
            case .review(let url): return "review:\(url.path)"
            }
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PreviewRepresentable(
                session: camera.session,
                onView: { camera.attachPreview($0) }
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            focusLayer

            if camera.grid { GridOverlay().ignoresSafeArea() }
            if camera.zebras, let image = camera.zebraImage {
                SensorOverlay(image: image, angle: camera.previewAngle, mirrored: camera.isFront).ignoresSafeArea()
            }
            if camera.peaking, let image = camera.peakingImage {
                SensorOverlay(image: image, angle: camera.previewAngle, mirrored: camera.isFront).ignoresSafeArea()
            }

            TeleprompterOverlay(model: prompter)

            VStack {
                PiPAnchor { source in
                    window.attach(source: source, model: prompter)
                }
                .frame(width: 180, height: 100)
                Spacer()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                topBar
                if camera.isRunning, !camera.didSeeTip { tip }
                if let message = camera.errorMessage { banner(message, warning: true) }
                if let message = camera.statusMessage, camera.copyProgress == nil { banner(message, warning: false) }
                if let progress = camera.copyProgress { copyCard(progress) }
                Spacer()
                    .allowsHitTesting(false)
                if camera.histogramEnabled, !camera.histogram.isEmpty {
                    HStack {
                        Spacer()
                        HistogramView(bins: camera.histogram)
                    }
                }
                if !camera.isRecording {
                    if let panel {
                        ControlPanel(camera: camera, panel: panel) { self.panel = nil }
                    }
                    chips
                }
                scriptTransport
                AudioMeter(
                    left: camera.audioLeft,
                    right: camera.audioRight,
                    clipping: camera.audioClipping,
                    microphone: camera.microphoneName
                )
                dock
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .zIndex(1)

            if let countdown {
                Text("\(countdown)")
                    .font(.system(size: 120, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 12)
                    .accessibilityLabel("Décompte \(countdown)")
                    .allowsHitTesting(false)
                    .zIndex(2)
            }

            if camera.permissionDenied { permission.zIndex(3) }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: appear)
        .onAppear(perform: connectWindow)
        .onDisappear(perform: disappear)
        .onChange(of: scenePhase) { _, phase in
            handlePhase(phase)
        }
        .onChange(of: camera.isRecording) { _, recording in
            if recording { panel = nil }
        }
        .sheet(item: $sheet, onDismiss: dismissSheet) { item in
            switch item {
            case .script:
                ScriptSheet(prompter: prompter)
            case .settings:
                SettingsSheet(camera: camera, prompter: prompter)
            case .review(let url):
                ReviewSheet(
                    url: url,
                    note: camera.reviewNote,
                    save: camera.saveToPhotos,
                    delete: camera.deleteReview,
                    close: camera.closeReview
                )
            }
        }
        .onChange(of: camera.reviewURL) { _, url in
            if let url {
                sheet = .review(url)
            } else if case .review = sheet {
                sheet = nil
            }
        }
    }

    /// Zone de visée. Les boutons, dessinés au-dessus, reçoivent le toucher avant elle.
    private var focusLayer: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .gesture(
                SpatialTapGesture().onEnded { value in
                    camera.focus(atViewPoint: value.location)
                }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { scale in
                        if pinchBase == nil { pinchBase = camera.zoom }
                        camera.selectZoom((pinchBase ?? camera.zoom) * Float(scale))
                    }
                    .onEnded { _ in pinchBase = nil }
            )
    }

    /// Ferme la relecture si on a balayé la feuille, sans refermer un autre écran à sa place.
    private func dismissSheet() {
        if sheet == nil, camera.reviewURL != nil {
            camera.closeReview()
        }
    }

    /// Définition, cadence et ouverture, sans morceau vide.
    private var formatLine: String {
        [camera.frameSize, CameraMath.fpsLabel(camera.fps), camera.apertureLabel]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Nom court du rendu affiché sur le bouton.
    private var lookButtonTitle: String {
        let name = (camera.importedLookTitle ?? "TEAL").uppercased()
        return name.count > 12 ? String(name.prefix(12)) : name
    }

    /// Ligne du haut : durée, format réel, et état d’enregistrement.
    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                camera.selectLook(camera.look == .teal ? .off : .teal)
            } label: {
                Text(lookButtonTitle)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(camera.look == .teal ? Color.white : Theme.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(camera.look == .teal ? Theme.rec : Color.white.opacity(0.35), lineWidth: 1.5)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(camera.look == .teal ? "Rendu \(camera.importedLookTitle ?? "teal") activé" : "Rendu coupé")
            HStack(spacing: 6) {
                Circle()
                    .fill(camera.isRecording ? Theme.rec : Color.white.opacity(0.35))
                    .frame(width: 8, height: 8)
                Text(camera.isRecording ? camera.timecode : "Prêt")
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(formatLine)
                    .font(.system(size: 12, weight: .semibold))
                Text("\(camera.codec.label) · \(camera.colorSpace.label)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 14))
    }

    /// Pastilles qui ouvrent obturation, ISO, balance, point et gain.
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                HudChip(
                    title: "OBT",
                    value: camera.exposureMode == .auto
                        ? CameraMath.shutterSpeedLabel(angle: camera.shutterAngle, fps: camera.fps)
                        : angleLabel(camera.shutterAngle),
                    detail: camera.exposureMode == .auto ? "Auto" : "Manuel",
                    active: panel == .shutter
                ) { toggle(.shutter) }
                HudChip(
                    title: "ISO",
                    value: "\(Int(camera.iso.rounded()))",
                    detail: camera.exposureMode == .manual ? "Manuel" : "Auto",
                    active: panel == .iso
                ) { toggle(.iso) }
                HudChip(
                    title: "BLANC",
                    value: "\(Int(camera.kelvin.rounded()))K",
                    detail: camera.whiteBalanceMode == .auto ? "Auto · ton \(Int(camera.tint.rounded()))" : "Verrouillée",
                    active: panel == .whiteBalance
                ) { toggle(.whiteBalance) }
                HudChip(
                    title: "POINT",
                    value: camera.focusMode.label,
                    detail: camera.isFront ? "Avant" : "Arrière",
                    active: panel == .focus
                ) { toggle(.focus) }
                HudChip(
                    title: "GAIN",
                    value: String(format: "%+.0f", camera.audioGainDB),
                    detail: "dB",
                    active: panel == .audio
                ) { toggle(.audio) }
                Button(action: camera.measureAndLock) {
                    Text(camera.isMeasuring ? "Mesure…" : "Verrouiller")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 14)
                        .background(Theme.amber, in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(camera.isMeasuring)
                .accessibilityLabel("Mesurer puis verrouiller l’exposition et la balance")
            }
        }
    }

    /// Lecture du texte, au milieu du bas : reculer, pause, avancer, et la vitesse.
    private var scriptTransport: some View {
        VStack(spacing: 14) {
            Button(action: toggleWindow) {
                HStack(spacing: 8) {
                    Image(systemName: window.isOpen ? "pip.exit" : "pip.enter")
                    Text(window.isOpen ? "Fermer la fenêtre" : "Fenêtre flottante")
                }
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(window.isOpen ? .black : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(window.isOpen ? Theme.amber : Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(window.isOpen ? "Fermer la fenêtre flottante" : "Ouvrir la fenêtre flottante")
            HStack(spacing: 8) {
                Text("Vitesse")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Slider(
                    value: Binding(get: { prompter.speed }, set: { prompter.setSpeed($0) }),
                    in: 16...240
                )
                .tint(Theme.amber)
                Text("\(Int(prompter.speed.rounded()))")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .frame(width: 36)
            }
            HStack(spacing: 26) {
                transportButton("Phrase précédente", system: "backward.fill", size: 62) {
                    prompter.jumpSentences(-1)
                }
                transportButton(
                    prompter.isPlaying ? "Pause" : "Lecture",
                    system: prompter.isPlaying ? "pause.fill" : "play.fill",
                    size: 80
                ) {
                    prompter.toggle()
                }
                transportButton("Phrase suivante", system: "forward.fill", size: 62) {
                    prompter.jumpSentences(1)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 28))
    }

    /// Bouton rond de lecture. Un appui le rétrécit, pour confirmer le toucher.
    private func transportButton(
        _ label: String,
        system: String,
        size: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color.white.opacity(0.18), in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.4), lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(TransportPressStyle())
        .accessibilityLabel(label)
    }

    /// Enregistrement, textes et réglages. La lecture du prompteur est au-dessus.
    private var dock: some View {
        HStack(spacing: 8) {
            dockButton("Textes", system: "list.bullet") { sheet = .script }
            recordButton
            dockButton("Début", system: "backward.end.fill") { prompter.restart() }
            dockButton("Réglages", system: "slider.horizontal.3") { sheet = .settings }
        }
        .padding(8)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 22))
    }

    /// Bouton d’enregistrement. Il ne se lance que si la caméra tourne.
    private var recordButton: some View {
        Button(action: arm) {
            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 3)
                    .frame(width: 68, height: 68)
                RoundedRectangle(cornerRadius: camera.isRecording ? 6 : 28)
                    .fill(Theme.rec)
                    .frame(width: camera.isRecording ? 26 : 52, height: camera.isRecording ? 26 : 52)
            }
        }
        .disabled((!camera.isRunning && !camera.isRecording) || camera.copyProgress != nil)
        .accessibilityLabel(camera.isRecording ? "Arrêter l’enregistrement" : "Enregistrer")
    }

    /// Conseil affiché une seule fois : où lire, et ce qui est vraiment filmé.
    private var tip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lis la ligne jaune, près de l’objectif. Le texte reste à l’écran : il n’est pas filmé. Verrouille l’exposition pour que l’image arrête de changer toute seule.")
                .font(.subheadline)
            Button("Compris", action: camera.dismissTip)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.amber, in: Capsule())
        }
        .padding(14)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 24)
    }

    /// Écran bloquant si la caméra ou le micro a été refusé.
    private var permission: some View {
        VStack(spacing: 14) {
            Text("Caméra et micro")
                .font(.title2.weight(.semibold))
            Text("Prompteur Cam en a besoin pour filmer. Rien n’est envoyé.")
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.muted)
            Button("Ouvrir les réglages", action: camera.openSystemSettings)
                .buttonStyle(.borderedProminent)
                .tint(Theme.amber)
                .foregroundStyle(.black)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.92))
    }

    /// Avancement de la copie vers le disque, pour montrer que l’app travaille encore.
    private func copyCard(_ progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(camera.statusMessage ?? "Copie vers le disque…")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            ProgressView(value: min(max(progress, 0), 1))
                .tint(Theme.amber)
            Text("\(Int((min(max(progress, 0), 1) * 100).rounded())) %")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.amber)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Copie vers le disque, \(Int((progress * 100).rounded())) pour cent")
    }

    /// Bandeau d’erreur ou d’information. Toucher le ferme.
    private func banner(_ text: String, warning: Bool) -> some View {
        Button {
            if warning { camera.errorMessage = nil } else { camera.statusMessage = nil }
        } label: {
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background((warning ? Theme.rec : Color.white.opacity(0.18)).opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    /// Bouton de la barre du bas. Le fond montre tout de suite que le doigt a touché.
    private func dockButton(_ label: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: system)
                    .font(.system(size: 18, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel(label)
    }

    /// Ouvre ou ferme le panneau correspondant à une pastille.
    private func toggle(_ next: Panel) {
        panel = panel == next ? nil : next
    }

    /// Affiche un angle entier, ou avec une décimale pour 172,8°.
    private func angleLabel(_ angle: Double) -> String {
        if abs(angle - angle.rounded()) < 0.05 { return "\(Int(angle.rounded()))°" }
        return String(format: "%.1f°", angle)
    }

    /// Démarre la visée, empêche la veille, et branche le défilement.
    private func appear() {
        UIApplication.shared.isIdleTimerDisabled = true
        camera.start()
        pump.onFrame = { prompter.advance($0) }
        pump.start()
    }

    /// Rend la veille et arrête le défilement quand on quitte l’écran.
    private func disappear() {
        UIApplication.shared.isIdleTimerDisabled = false
        pump.stop()
        countdownTask?.cancel()
    }

    /// Relie la fenêtre flottante à la caméra : elle la libère, puis la rend à la fermeture.
    private func connectWindow() {
        window.onHold = { await camera.holdForWindow() }
        window.onResume = { camera.resumeFromWindow() }
        window.onNotice = { camera.statusMessage = $0 }
    }

    /// Ouvre le texte au-dessus des autres apps, ou ferme cette fenêtre.
    private func toggleWindow() {
        if window.isOpen {
            window.close()
            return
        }
        guard !camera.isRecording else {
            camera.statusMessage = "Arrête la prise avant d’ouvrir la fenêtre."
            return
        }
        prompter.play()
        Task {
            await camera.holdForWindow()
            window.open()
        }
    }

    /// Ferme proprement une prise si l’app passe à l’arrière-plan, puis reprend la visée.
    private func handlePhase(_ phase: ScenePhase) {
        if phase == .background {
            countdownTask?.cancel()
            countdown = nil
            if window.isFloating {
                window.noteBackground()
            } else {
                Task { await camera.handleBackground() }
            }
        } else if phase == .active {
            window.noteForeground()
        }
    }

    /// Lance ou arrête la prise. Le décompte, s’il est actif, n’est pas enregistré.
    private func arm() {
        if camera.isRecording {
            countdownTask?.cancel()
            countdown = nil
            Task {
                await camera.stopRecording()
                prompter.pause()
            }
            return
        }
        guard camera.isRunning else { return }
        countdownTask?.cancel()
        if prompter.countdown {
            countdownTask = Task { await runCountdown() }
        } else {
            beginTake()
        }
    }

    /// Compte 3, 2, 1, puis démarre la prise si on n’a pas annulé.
    private func runCountdown() async {
        for value in stride(from: 3, through: 1, by: -1) {
            if Task.isCancelled { return }
            countdown = value
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        countdown = nil
        if !Task.isCancelled { beginTake() }
    }

    /// Démarre l’enregistrement, et le texte si l’option est cochée.
    private func beginTake() {
        guard camera.startRecording(scriptTitle: prompter.title) else { return }
        if prompter.scrollWithRecord {
            prompter.restart()
            prompter.play()
        }
    }

}

/// Réduit le bouton rond tant que le doigt est dessus.
private struct TransportPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Assombrit le bouton tant que le doigt est dessus, pour confirmer le toucher.
private struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed ? Theme.amber.opacity(0.45) : Color.white.opacity(0.14),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}
