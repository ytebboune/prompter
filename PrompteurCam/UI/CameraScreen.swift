import SwiftUI

/// Écran unique : visée, réglages de caméra, prompteur et enregistrement.
struct CameraScreen: View {
    @StateObject private var camera = CameraController()
    @StateObject private var prompter = TeleprompterModel()
    @StateObject private var pump = FramePump()
    @Environment(\.scenePhase) private var scenePhase

    @State private var panel: Panel?
    @State private var showSettings = false
    @State private var showScript = false
    @State private var countdown: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var pinchBase: Float = 1

    /// Panneau ouvert depuis une pastille.
    enum Panel {
        case shutter
        case iso
        case whiteBalance
        case audio
        case focus
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PreviewRepresentable(
                session: camera.session,
                onLayer: { camera.attachPreview($0) },
                onTap: { camera.focus(at: $0) },
                onPinch: { state, scale in
                    if state == .began { pinchBase = camera.zoom }
                    camera.selectZoom(pinchBase * Float(scale))
                }
            )
            .ignoresSafeArea()

            if camera.grid { GridOverlay().ignoresSafeArea() }
            if camera.zebras, let image = camera.zebraImage {
                SensorOverlay(image: image, angle: camera.previewAngle, mirrored: camera.isFront).ignoresSafeArea()
            }
            if camera.peaking, let image = camera.peakingImage {
                SensorOverlay(image: image, angle: camera.previewAngle, mirrored: camera.isFront).ignoresSafeArea()
            }

            TeleprompterOverlay(model: prompter)

            VStack(spacing: 10) {
                topBar
                if let message = camera.errorMessage { banner(message, warning: true) }
                if let message = camera.statusMessage { banner(message, warning: false) }
                Spacer()
                if camera.histogramEnabled, !camera.histogram.isEmpty {
                    HStack {
                        Spacer()
                        HistogramView(bins: camera.histogram)
                    }
                }
                if let panel {
                    ControlPanel(camera: camera, panel: panel) { self.panel = nil }
                }
                chips
                AudioMeter(left: camera.audioLeft, right: camera.audioRight, clipping: camera.audioClipping)
                dock
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if let countdown {
                Text("\(countdown)")
                    .font(.system(size: 120, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 12)
                    .accessibilityLabel("Décompte \(countdown)")
            }

            if camera.isRunning, !camera.didSeeTip { tip }
            if camera.permissionDenied { permission }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: appear)
        .onDisappear(perform: disappear)
        .onChange(of: scenePhase) { _, phase in
            handlePhase(phase)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(camera: camera, prompter: prompter)
        }
        .sheet(isPresented: $showScript) {
            ScriptSheet(prompter: prompter)
        }
        .sheet(isPresented: reviewShown) {
            if let url = camera.reviewURL {
                ReviewSheet(
                    url: url,
                    save: camera.saveToPhotos,
                    delete: camera.deleteReview,
                    close: camera.closeReview
                )
            }
        }
    }

    /// Ligne du haut : durée, format réel, et état d’enregistrement.
    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(camera.isRecording ? Theme.rec : Color.white.opacity(0.35))
                    .frame(width: 8, height: 8)
                Text(camera.isRecording ? camera.timecode : "Prêt")
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(camera.frameSize) · \(CameraMath.fpsLabel(camera.fps))")
                    .font(.system(size: 12, weight: .semibold))
                Text(camera.codec.label)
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
                    value: angleLabel(camera.shutterAngle),
                    detail: CameraMath.shutterSpeedLabel(angle: camera.shutterAngle, fps: camera.fps),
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
                    detail: camera.whiteBalanceMode.label,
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

    /// Lecture du texte, enregistrement, accès au script et aux réglages.
    private var dock: some View {
        HStack(spacing: 14) {
            roundButton("Texte", system: "text.alignleft") { showScript = true }
            roundButton(prompter.isPlaying ? "Pause" : "Texte", system: prompter.isPlaying ? "pause.fill" : "play.fill") {
                prompter.toggle()
            }
            recordButton
            roundButton("Début", system: "backward.end.fill") { prompter.restart() }
            roundButton("Réglages", system: "slider.horizontal.3") { showSettings = true }
        }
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
        .disabled(!camera.isRunning && !camera.isRecording)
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

    /// Bouton rond de la barre du bas.
    private func roundButton(_ label: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: system)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(.white)
            .frame(width: 58, height: 52)
        }
        .buttonStyle(.plain)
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

    /// Ferme proprement une prise si l’app passe à l’arrière-plan, puis reprend la visée.
    private func handlePhase(_ phase: ScenePhase) {
        if phase == .background {
            countdownTask?.cancel()
            countdown = nil
            Task { await camera.handleBackground() }
        } else if phase == .active {
            camera.start()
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
        guard camera.startRecording() else { return }
        if prompter.scrollWithRecord {
            prompter.restart()
            prompter.play()
        }
    }

    /// Présente la relecture tant qu’une prise vient d’être écrite.
    private var reviewShown: Binding<Bool> {
        Binding(
            get: { camera.reviewURL != nil },
            set: { if !$0 { camera.closeReview() } }
        )
    }
}
