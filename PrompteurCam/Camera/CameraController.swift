import AVFoundation
import Combine
import Foundation
import Photos
import UIKit

/// Objectif proposé dans le sélecteur. L’identifiant est celui du système, pas un nom saisi.
struct LensOption: Identifiable, Equatable {
    let id: String
    let name: String
    let isFront: Bool
}

/// Pilote la caméra et le micro. Le texte du prompteur n’entre jamais ici :
/// le fichier est fait uniquement des images du capteur et du son du micro.
final class CameraController: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published private(set) var isRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var isMeasuring = false
    @Published private(set) var permissionDenied = false
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    @Published private(set) var lenses: [LensOption] = []
    @Published private(set) var currentLensID: String?
    @Published private(set) var isFront = true
    @Published private(set) var previewAngle: CGFloat = 90

    @Published private(set) var resolution: ResolutionBucket
    @Published private(set) var fps: Double
    @Published private(set) var colorSpace: ColorSpaceChoice
    @Published private(set) var look: LookChoice
    @Published private(set) var importedLookTitle: String?
    @Published private(set) var codec: VideoCodecChoice
    @Published private(set) var quality: QualityLevel
    @Published private(set) var audioFormat: AudioFormatChoice
    @Published private(set) var exposureMode: ExposureModeChoice
    @Published private(set) var shutterAngle: Double
    @Published private(set) var iso: Float
    @Published private(set) var exposureBias: Float
    @Published private(set) var whiteBalanceMode: WhiteBalanceModeChoice
    @Published private(set) var kelvin: Float
    @Published private(set) var tint: Float
    @Published private(set) var focusMode: FocusModeChoice
    @Published private(set) var lensPosition: Float
    @Published private(set) var zoom: Float
    @Published private(set) var stabilization: Bool
    @Published private(set) var zebras: Bool
    @Published private(set) var zebraIRE: Float
    @Published private(set) var peaking: Bool
    @Published private(set) var histogramEnabled: Bool
    @Published private(set) var grid: Bool
    @Published private(set) var audioGainDB: Float
    @Published private(set) var didSeeTip: Bool

    @Published private(set) var isoMin: Float = 50
    @Published private(set) var isoMax: Float = 3200
    @Published private(set) var zoomMin: Float = 1
    @Published private(set) var zoomMax: Float = 1
    @Published private(set) var availableRates: [Double] = [30]
    @Published private(set) var availableBuckets: [ResolutionBucket] = [.p1080]
    @Published private(set) var availableColors: [ColorSpaceChoice] = [.sdr]
    @Published private(set) var supportedCodecs: [VideoCodecChoice] = [.hevc, .h264]
    @Published private(set) var frameSize = ""
    @Published private(set) var apertureLabel = ""
    @Published private(set) var canManualExposure = true
    @Published private(set) var canManualFocus = true
    @Published private(set) var megabytesPerMinute = 0

    @Published private(set) var audioLeft: Float = 0
    @Published private(set) var audioRight: Float = 0
    @Published private(set) var audioClipping = false
    @Published private(set) var microphoneName = "Micro de l’iPhone"
    @Published private(set) var histogram: [Float] = []
    @Published private(set) var zebraImage: CGImage?
    @Published private(set) var peakingImage: CGImage?
    @Published private(set) var timecode = "00:00:00:00"
    @Published private(set) var reviewURL: URL?
    @Published private(set) var reviewNote: String?
    @Published private(set) var copyProgress: Double?
    @Published private(set) var takeFolderName = TakeDestination.localTitle
    @Published private(set) var hasCustomTakeFolder = false

    private let sessionQueue = DispatchQueue(label: "prompteur.session")
    private let videoQueue = DispatchQueue(label: "prompteur.video")
    private let audioQueue = DispatchQueue(label: "prompteur.audio")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let recorder = VideoRecorder()
    private var settings: CameraSettings
    private var device: AVCaptureDevice?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private weak var previewView: PreviewUIView?
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservations: [NSKeyValueObservation] = []
    private var observers: [NSObjectProtocol] = []
    private var captureAngle: CGFloat = 90
    private var pixelWidth = 1920
    private var pixelHeight = 1080
    private var configured = false
    private var startInFlight = false
    private let holdLock = NSLock()
    private var heldForWindow = false
    private var frameSkip = 0
    private var lastMeter = Date.distantPast
    private var recordingStartedAt: Date?
    private var recordingTimer: Timer?
    private var reviewAccess: ScopedFolder?
    private let toolLock = NSLock()
    private var tools = ToolState()
    private let measureLock = NSLock()
    private var measureToken = 0
    private let lookQueue = DispatchQueue(label: "fr.perso.prompteurcam.look", qos: .userInitiated)
    private let lookRenderer = LookRenderer()
    private var lookPending = false
    private let lookLock = NSLock()
    private var lastLiveNote = Date.distantPast

    /// Reprend les derniers réglages. La caméra ne s’ouvre qu’au moment voulu.
    override init() {
        let stored = SettingsStore.loadCamera()
        settings = stored
        resolution = stored.resolution
        fps = stored.fps
        colorSpace = stored.colorSpace
        look = LookStore.load()
        codec = stored.codec
        quality = stored.quality
        audioFormat = stored.audioFormat
        exposureMode = stored.exposureMode
        shutterAngle = stored.shutterAngle
        iso = stored.iso
        exposureBias = stored.exposureBias
        whiteBalanceMode = stored.whiteBalanceMode
        kelvin = stored.kelvin
        tint = stored.tint
        focusMode = stored.focusMode
        lensPosition = stored.lensPosition
        zoom = stored.zoom
        stabilization = stored.stabilization
        zebras = stored.zebras
        zebraIRE = stored.zebraIRE
        peaking = stored.peaking
        histogramEnabled = stored.histogram
        grid = stored.grid
        audioGainDB = stored.audioGainDB
        didSeeTip = stored.didSeeTip
        super.init()
        takeFolderName = TakeDestination.displayName
        hasCustomTakeFolder = TakeDestination.hasChoice
        tools.zebras = stored.zebras
        tools.peaking = stored.peaking
        tools.histogram = stored.histogram
        tools.zebraIRE = stored.zebraIRE
        tools.gainDB = stored.audioGainDB
        tools.look = look
        tools.gradeLog = stored.colorSpace.isLogOrHDR
        if let table = CubeStore.load() {
            importedLookTitle = table.title
            lookRenderer.install(table)
        }
        session.sessionPreset = .inputPriority
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        session.automaticallyConfiguresApplicationAudioSession = false
        observeSession()
        refreshEstimate(width: pixelWidth, height: pixelHeight)
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        let session = session
        sessionQueue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    /// Demande la caméra et le micro, puis démarre la visée. Sans accord, rien n’est ouvert.
    func start() {
        guard !isHeldForWindow(), !isRunning, !startInFlight else { return }
        startInFlight = true
        Task {
            let video = await AVCaptureDevice.requestAccess(for: .video)
            let audio = await AVCaptureDevice.requestAccess(for: .audio)
            await MainActor.run {
                guard video, audio else {
                    self.permissionDenied = true
                    self.errorMessage = "Autorise la caméra et le micro dans Réglages. La vidéo reste sur l’iPhone."
                    self.startInFlight = false
                    return
                }
                self.permissionDenied = false
                self.sessionQueue.async { [weak self] in
                    self?.resumeOrConfigure()
                }
            }
        }
    }

    /// Coupe la visée quand l’app passe à l’arrière-plan, après avoir fermé une prise en cours.
    func handleBackground() async {
        if isRecording {
            await stopRecording()
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
        isRunning = false
    }

    /// Coupe la caméra et le micro pour laisser une autre app filmer. La fenêtre de texte peut rester ouverte.
    func holdForWindow() async {
        setHeldForWindow(true)
        if isRecording {
            await stopRecording()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                if let self, self.session.isRunning { self.session.stopRunning() }
                continuation.resume()
            }
        }
        await MainActor.run {
            self.isRunning = false
            self.startInFlight = false
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// Rend la caméra à cette app après la fermeture de la fenêtre flottante.
    func resumeFromWindow() {
        setHeldForWindow(false)
        start()
    }

    /// Vrai tant que la fenêtre flottante garde la caméra libre pour une autre app.
    private func isHeldForWindow() -> Bool {
        holdLock.lock()
        defer { holdLock.unlock() }
        return heldForWindow
    }

    /// Mémorise que la caméra doit rester libre, ou qu’elle peut reprendre.
    private func setHeldForWindow(_ value: Bool) {
        holdLock.lock()
        heldForWindow = value
        holdLock.unlock()
    }

    /// Reçoit la visée pour la tenir droite, et pour y poser le rendu coloré sans redessiner l’écran.
    func attachPreview(_ view: PreviewUIView) {
        previewView = view
        previewLayer = view.previewLayer
        guard let device else { return }
        installRotation(for: device)
    }

    /// Ferme le conseil du premier lancement.
    func dismissTip() {
        didSeeTip = true
        settings.didSeeTip = true
        SettingsStore.save(settings)
    }

    /// Change d’objectif. Refusé pendant une prise : les dimensions du fichier doivent rester fixes.
    func selectLens(_ id: String) {
        guard !isRecording else { return }
        guard id != currentLensID, id.count < 160 else { return }
        settings.lensID = id
        SettingsStore.save(settings)
        sessionQueue.async { [weak self] in
            self?.swapLens(id: id)
        }
    }

    /// Choisit la famille de définition, puis le format réel le plus proche.
    func selectResolution(_ bucket: ResolutionBucket) {
        guard !isRecording else { return }
        resolution = bucket
        settings.resolution = bucket
        commitCameraChange(reformat: true)
    }

    /// Fixe la cadence. L’angle d’obturation est réappliqué, car la vitesse en dépend.
    func selectFPS(_ value: Double) {
        guard !isRecording else { return }
        guard CameraMath.standardFrameRates.contains(where: { abs($0 - value) < 0.05 }) else { return }
        fps = value
        settings.fps = value
        commitCameraChange(reformat: true)
    }

    /// Choisit SDR, P3, HLG, Apple Log ou Apple Log 2 si l’objectif le propose.
    func selectColor(_ value: ColorSpaceChoice) {
        guard !isRecording else { return }
        colorSpace = value
        settings.colorSpace = value
        updateTools { $0.gradeLog = value.isLogOrHDR }
        commitCameraChange(reformat: true)
    }

    /// Active ou coupe le rendu de la visée. Le fichier enregistré ne change pas.
    func selectLook(_ value: LookChoice) {
        look = value
        if value == .off { previewView?.showGraded(nil) }
        updateTools { $0.look = value }
        LookStore.save(value)
    }

    /// Copie un .cube exporté ailleurs et l’utilise pour la visée. Le chemin d’origine n’est pas conservé.
    func importLookCube(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "cube" else {
            errorMessage = "Choisis un fichier .cube."
            return
        }
        let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        guard info?.isDirectory != true, let bytes = info?.fileSize, bytes > 0, bytes <= CubeFile.maxBytes else {
            errorMessage = "Ce fichier est vide ou trop lourd."
            return
        }
        guard let data = try? Data(contentsOf: url),
              data.count <= CubeFile.maxBytes,
              let table = CubeFile.parse(data) else {
            errorMessage = "Ce cube n’est pas un LUT 17 ou 33 utilisable."
            return
        }
        guard CubeStore.save(table) else {
            errorMessage = "Le rendu n’a pas pu être enregistré."
            return
        }
        importedLookTitle = table.title
        lookRenderer.install(table)
        selectLook(.teal)
        errorMessage = nil
        statusMessage = "Visée : \(table.title)."
    }

    /// Revient au rendu intégré. Le fichier importé est effacé de l’app.
    func clearImportedLook() {
        CubeStore.clear()
        importedLookTitle = nil
        lookRenderer.install(nil)
        previewView?.showGraded(nil)
        statusMessage = "Rendu d’origine rétabli."
    }

    /// Choisit le codec. Le débit ne s’applique pas au ProRes.
    func selectCodec(_ value: VideoCodecChoice) {
        guard !isRecording else { return }
        guard supportedCodecs.contains(value) else { return }
        codec = value
        settings.codec = value
        commitCameraChange(reformat: true)
    }

    /// Choisit le palier de débit H.264 ou HEVC.
    func selectQuality(_ value: QualityLevel) {
        guard !isRecording else { return }
        quality = value
        settings.quality = value
        SettingsStore.save(settings)
        refreshEstimate(width: pixelWidth, height: pixelHeight)
    }

    /// Choisit AAC ou PCM. Le PCM prend plus de place et n’est pas compressé.
    func selectAudioFormat(_ value: AudioFormatChoice) {
        guard !isRecording else { return }
        audioFormat = value
        settings.audioFormat = value
        SettingsStore.save(settings)
    }

    /// Passe l’exposition en manuel ou en auto.
    func selectExposureMode(_ value: ExposureModeChoice) {
        cancelMeasure()
        exposureMode = value
        settings.exposureMode = value
        commitCameraChange(reformat: false, part: .exposure)
    }

    /// Règle l’angle d’obturation. 180° est le rendu cinéma habituel.
    func selectShutterAngle(_ value: Double) {
        cancelMeasure()
        let angle = CameraMath.clamp(value, min: 1, max: 360)
        shutterAngle = angle
        settings.shutterAngle = angle
        exposureMode = .manual
        settings.exposureMode = .manual
        commitCameraChange(reformat: false, part: .exposure)
    }

    /// Règle l’ISO dans la plage réelle de l’objectif.
    func selectISO(_ value: Float) {
        cancelMeasure()
        let next = CameraMath.clamp(value.isFinite ? value : iso, min: isoMin, max: isoMax)
        iso = next
        settings.iso = next
        exposureMode = .manual
        settings.exposureMode = .manual
        commitCameraChange(reformat: false, part: .exposure)
    }

    /// Correction d’exposition quand le mode auto est actif, en valeurs d’IL.
    func selectExposureBias(_ value: Float) {
        let next = CameraMath.clamp(value.isFinite ? value : 0, min: -3, max: 3)
        exposureBias = next
        settings.exposureBias = next
        commitCameraChange(reformat: false, part: .exposure)
    }

    /// Verrouille la balance ou la laisse suivre la scène.
    func selectWhiteBalanceMode(_ value: WhiteBalanceModeChoice) {
        cancelMeasure()
        whiteBalanceMode = value
        settings.whiteBalanceMode = value
        commitCameraChange(reformat: false, part: .whiteBalance)
    }

    /// Règle la température de couleur en kelvins.
    func selectKelvin(_ value: Float) {
        cancelMeasure()
        let next = CameraMath.clamp(value.isFinite ? value : 5600, min: 2500, max: 10_000)
        kelvin = next
        settings.kelvin = next
        whiteBalanceMode = .locked
        settings.whiteBalanceMode = .locked
        commitCameraChange(reformat: false, part: .whiteBalance)
    }

    /// Règle la teinte vert / magenta.
    func selectTint(_ value: Float) {
        cancelMeasure()
        let next = CameraMath.clamp(value.isFinite ? value : 0, min: -50, max: 50)
        tint = next
        settings.tint = next
        whiteBalanceMode = .locked
        settings.whiteBalanceMode = .locked
        commitCameraChange(reformat: false, part: .whiteBalance)
    }

    /// Choisit la mise au point continue ou une position fixe.
    func selectFocusMode(_ value: FocusModeChoice) {
        focusMode = value
        settings.focusMode = value
        commitCameraChange(reformat: false, part: .focus)
    }

    /// Position manuelle de la mise au point, de tout près à l’infini.
    func selectLensPosition(_ value: Float) {
        let next = CameraMath.clamp(value.isFinite ? value : 0.6, min: 0, max: 1)
        lensPosition = next
        settings.lensPosition = next
        focusMode = .manual
        settings.focusMode = .manual
        commitCameraChange(reformat: false, part: .focus)
    }

    /// Convertit un toucher de l’écran vers le capteur, puis fait le point.
    func focus(atViewPoint point: CGPoint) {
        guard let layer = previewLayer, layer.bounds.width > 1, layer.bounds.height > 1 else { return }
        let local = CGPoint(
            x: CameraMath.clamp(point.x, min: 0, max: layer.bounds.width),
            y: CameraMath.clamp(point.y, min: 0, max: layer.bounds.height)
        )
        focus(at: layer.captureDevicePointConverted(fromLayerPoint: local))
    }

    /// Fait le point à l’endroit touché sur la visée. Le point est déjà dans le repère du capteur.
    func focus(at devicePoint: CGPoint) {
        guard isRunning else { return }
        let x = CameraMath.clamp(devicePoint.x, min: 0, max: 1)
        let y = CameraMath.clamp(devicePoint.y, min: 0, max: 1)
        let point = CGPoint(x: x, y: y)
        let exposure = exposureMode
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            self.locked(device) {
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                }
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if exposure == .auto, device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                }
            }
        }
    }

    /// Règle le zoom dans la plage de l’objectif.
    func selectZoom(_ value: Float) {
        let next = CameraMath.clamp(value.isFinite ? value : 1, min: zoomMin, max: max(zoomMin, zoomMax))
        zoom = next
        settings.zoom = next
        SettingsStore.save(settings)
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            self.locked(device) { self.applyZoom(on: device, factor: CGFloat(next)) }
        }
    }

    /// Active la stabilisation. Elle rogne un peu l’image, donc elle est coupée par défaut.
    func selectStabilization(_ enabled: Bool) {
        guard !isRecording else { return }
        stabilization = enabled
        settings.stabilization = enabled
        SettingsStore.save(settings)
        sessionQueue.async { [weak self] in
            self?.applyStabilization(enabled)
        }
    }

    /// Affiche ou cache les zébras de surexposition.
    func selectZebras(_ enabled: Bool) {
        zebras = enabled
        settings.zebras = enabled
        updateTools { $0.zebras = enabled }
        if !enabled { zebraImage = nil }
        SettingsStore.save(settings)
    }

    /// Seuil des zébras, en IRE. 100 correspond aux hautes lumières écrêtées.
    func selectZebraIRE(_ value: Float) {
        let next = CameraMath.clamp(value.isFinite ? value : 95, min: 70, max: 100)
        zebraIRE = next
        settings.zebraIRE = next
        updateTools { $0.zebraIRE = next }
        SettingsStore.save(settings)
    }

    /// Affiche les contours nets pour aider la mise au point.
    func selectPeaking(_ enabled: Bool) {
        peaking = enabled
        settings.peaking = enabled
        updateTools { $0.peaking = enabled }
        if !enabled { peakingImage = nil }
        SettingsStore.save(settings)
    }

    /// Affiche l’histogramme de luminance.
    func selectHistogram(_ enabled: Bool) {
        histogramEnabled = enabled
        settings.histogram = enabled
        updateTools { $0.histogram = enabled }
        if !enabled { histogram = [] }
        SettingsStore.save(settings)
    }

    /// Affiche la grille des tiers.
    func selectGrid(_ enabled: Bool) {
        grid = enabled
        settings.grid = enabled
        SettingsStore.save(settings)
    }

    /// Gain du micro en décibels, appliqué sur une copie des échantillons avant l’écriture.
    func selectAudioGain(_ value: Float) {
        let next = CameraMath.clamp(value.isFinite ? value : 0, min: -24, max: 24)
        audioGainDB = next
        settings.audioGainDB = next
        updateTools { $0.gainDB = next }
        SettingsStore.save(settings)
    }

    /// Mesure la scène pendant un court instant, puis verrouille exposition et balance.
    func measureAndLock() {
        let token = bumpMeasure()
        let rate = fps
        isMeasuring = true
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            self.locked(device) {
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            }
            self.sessionQueue.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, self.currentMeasure() == token else {
                    self?.publish { $0.isMeasuring = false }
                    return
                }
                self.lockMeasured(fps: rate)
            }
        }
    }

    /// Démarre une prise. Retourne faux si le disque ou le codec refuse.
    @discardableResult
    func startRecording(scriptTitle: String) -> Bool {
        guard isRunning, !isRecording, copyProgress == nil else { return false }
        if !ensureDiskSpace() { return false }
        let bitrate = codec.isProRes ? nil : CameraMath.videoBitrate(bucket: resolution, fps: fps, quality: quality)
        do {
            _ = try recorder.start(
                codec: codec,
                bitrate: bitrate,
                audioFormat: audioFormat,
                angle: captureAngle,
                mirror: isFront,
                title: scriptTitle
            )
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        updateTools { $0.recording = true }
        isRecording = true
        audioClipping = false
        timecode = "00:00:00:00"
        statusMessage = nil
        startClock()
        return true
    }

    /// Ferme le fichier. S’il est valide, la feuille de relecture s’ouvre.
    func stopRecording() async {
        guard isRecording else { return }
        updateTools { $0.recording = false }
        recordingTimer?.invalidate()
        recordingTimer = nil
        recordingStartedAt = nil
        let recordedCodec = codec
        let result = await recorder.stop()
        isRecording = false
        timecode = "00:00:00:00"
        switch result {
        case .success(let url):
            guard VideoRecorder.isManagedTake(url) else {
                errorMessage = "La prise n’a pas pu être vérifiée."
                return
            }
            if TakeDestination.hasChoice {
                statusMessage = "Copie vers \(TakeDestination.displayName)…"
                copyProgress = 0
            }
            let placed = await Self.copyTake(url) { [weak self] fraction in
                self?.copyProgress = fraction
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.copyProgress = nil
                guard VideoRecorder.isManagedTake(placed.url) else {
                    placed.access?.close()
                    self.errorMessage = "La prise n’a pas pu être vérifiée."
                    return
                }
                self.releaseReviewAccess()
                self.reviewAccess = placed.access
                self.reviewNote = placed.notice
                self.reviewURL = placed.url
                if placed.diskDisconnected {
                    self.errorMessage = placed.notice
                    self.statusMessage = nil
                } else if let notice = placed.notice {
                    self.statusMessage = notice
                }
            }
        case .failure(let error):
            if case .notStarted = error, recordedCodec.isProRes {
                errorMessage = "ProRes n’est pas disponible avec cet objectif ou cette cadence. Passe en HEVC, ou choisis 1080p."
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Copie la dernière prise dans Photos, sans lire le reste de la photothèque.
    func saveToPhotos() {
        guard let url = reviewURL, VideoRecorder.isManagedTake(url) else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.publish { $0.errorMessage = "Photos a refusé l’ajout. Utilise Partager pour ranger la prise dans Fichiers." }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            } completionHandler: { [weak self] ok, _ in
                self?.publish {
                    if ok {
                        $0.statusMessage = "Prise ajoutée à Photos."
                        $0.errorMessage = nil
                    } else {
                        $0.errorMessage = "Impossible d’ajouter la vidéo à Photos."
                    }
                }
            }
        }
    }

    /// Mémorise le dossier renvoyé par Fichiers. Le chemin n’est pas recopié à la main.
    func chooseTakeFolder(_ url: URL) {
        guard !isRecording else { return }
        do {
            try TakeDestination.remember(url)
            takeFolderName = TakeDestination.displayName
            hasCustomTakeFolder = TakeDestination.hasChoice
            errorMessage = nil
            statusMessage = "Les prochaines prises iront dans \(takeFolderName)."
        } catch {
            errorMessage = "Ce dossier ne peut pas recevoir les vidéos."
        }
    }

    /// Les prises suivantes restent dans l’iPhone.
    func clearTakeFolder() {
        guard !isRecording else { return }
        TakeDestination.clear()
        takeFolderName = TakeDestination.localTitle
        hasCustomTakeFolder = false
        statusMessage = "Les prises restent dans l’iPhone, dossier Prises."
    }

    /// Ferme la relecture sans effacer le fichier.
    func closeReview() {
        reviewURL = nil
        reviewNote = nil
        releaseReviewAccess()
    }

    /// Supprime la prise seulement si elle est dans un dossier autorisé.
    func deleteReview() {
        guard let url = reviewURL, VideoRecorder.isManagedTake(url) else {
            reviewURL = nil
            reviewNote = nil
            releaseReviewAccess()
            return
        }
        do {
            try FileManager.default.removeItem(at: url)
            reviewURL = nil
            reviewNote = nil
            releaseReviewAccess()
        } catch {
            errorMessage = "La prise n’a pas pu être effacée."
        }
    }

    /// Copie hors du fil principal, et ramène l’avancement sur le fil de l’écran.
    private static func copyTake(_ url: URL, onProgress: @escaping (Double) -> Void) async -> PlacedTake {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let placed = TakeDestination.place(local: url) { fraction in
                    DispatchQueue.main.async { onProgress(fraction) }
                }
                continuation.resume(returning: placed)
            }
        }
    }

    /// Ferme l’accès au disque externe une fois la relecture terminée.
    private func releaseReviewAccess() {
        reviewAccess?.close()
        reviewAccess = nil
    }

    /// Ouvre Réglages de l’iPhone sur cette app.
    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// Reçoit une image ou du son. Le texte affiché par-dessus la visée n’est pas dans ces tampons.
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoOutput {
            handleVideo(sampleBuffer)
        } else if output === audioOutput {
            handleAudio(sampleBuffer)
        }
    }
}

private extension CameraController {
    struct ToolState {
        var recording = false
        var zebras = false
        var peaking = false
        var histogram = false
        var zebraIRE: Float = 95
        var gainDB: Float = 0
        var look: LookChoice = .teal
        var gradeLog = true
        var previewAngle: CGFloat = 90
        var mirror = true
    }

    enum ChangePart {
        case exposure
        case whiteBalance
        case focus
    }

    /// Écoute les coupures de la caméra pour les expliquer, ou relancer après un reset système.
    func observeSession() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError,
            object: session,
            queue: .main
        ) { [weak self] note in
            self?.handleRuntimeError(note)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            self?.refreshMicrophoneRoute()
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionWasInterrupted,
            object: session,
            queue: .main
        ) { [weak self] note in
            let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            if reason == AVCaptureSession.InterruptionReason.videoDeviceInUseByAnotherClient.rawValue {
                self?.errorMessage = "La caméra est prise par une autre app. Ferme-la, puis reviens."
            }
        })
    }

    /// Relance la session si le système a réinitialisé les services média.
    func handleRuntimeError(_ note: Notification) {
        guard let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError else { return }
        if error.code == .mediaServicesWereReset {
            sessionQueue.async { [weak self] in
                self?.configured = false
                self?.resumeOrConfigure()
            }
        } else {
            errorMessage = "La caméra a été interrompue."
        }
    }

    /// Démarre une session déjà prête, ou la construit.
    func resumeOrConfigure() {
        if isHeldForWindow() {
            publish { $0.isRunning = false; $0.startInFlight = false }
            return
        }
        if session.isRunning {
            publish { $0.isRunning = true; $0.startInFlight = false }
            return
        }
        if configured, !session.inputs.isEmpty {
            activateAudioSession()
            session.startRunning()
            let running = session.isRunning
            publish { $0.isRunning = running; $0.startInFlight = false }
            return
        }
        configureAndStart()
    }

    /// Monte l’objectif, les sorties, puis applique les réglages mémorisés.
    func configureAndStart() {
        activateAudioSession()
        let devices = discoverDevices()
        let options = devices.map { LensOption(id: $0.uniqueID, name: Self.lensTitle($0), isFront: $0.position == .front) }
        guard let chosen = preferredDevice(in: devices) else {
            publish {
                $0.errorMessage = "Aucune caméra utilisable sur cet appareil."
                $0.startInFlight = false
            }
            return
        }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        do {
            let input = try AVCaptureDeviceInput(device: chosen)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                publish { $0.errorMessage = "Impossible d’ouvrir cet objectif."; $0.startInFlight = false }
                return
            }
            session.addInput(input)
            addMicrophoneInput()
        } catch {
            session.commitConfiguration()
            publish { $0.errorMessage = "Impossible d’ouvrir la caméra."; $0.startInFlight = false }
            return
        }
        if !session.outputs.contains(where: { $0 === videoOutput }) {
            videoOutput.alwaysDiscardsLateVideoFrames = false
            videoOutput.videoSettings = nil
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        }
        if !session.outputs.contains(where: { $0 === audioOutput }) {
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        }
        session.commitConfiguration()
        device = chosen
        configured = true
        applyFormat(settings, probe: false)
        if !session.isRunning { session.startRunning() }
        if !readTools().recording { probeCodecs() }
        let shouldMeasure = !settings.didMeasureOnce && settings.exposureMode == .manual
        let running = session.isRunning
        let microphone = Self.microphoneLabel()
        let hasMic = session.inputs.contains { ($0 as? AVCaptureDeviceInput)?.device.hasMediaType(.audio) == true }
        publish {
            $0.lenses = options
            $0.currentLensID = chosen.uniqueID
            $0.isFront = chosen.position == .front
            $0.microphoneName = microphone
            $0.isRunning = running
            if !hasMic { $0.statusMessage = "Le micro n’est pas entré dans la prise. La vidéo serait muette." }
            $0.startInFlight = false
            $0.errorMessage = nil
            if self.previewLayer != nil { $0.installRotation(for: chosen) }
            if shouldMeasure {
                $0.settings.didMeasureOnce = true
                SettingsStore.save($0.settings)
                $0.measureAndLock()
            }
        }
    }

    /// Remplace l’entrée caméra sans recréer les sorties.
    func swapLens(id: String) {
        let devices = discoverDevices()
        guard let chosen = devices.first(where: { $0.uniqueID == id }) else { return }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        guard let input = try? AVCaptureDeviceInput(device: chosen), session.canAddInput(input) else {
            session.commitConfiguration()
            publish { $0.errorMessage = "Cet objectif ne peut pas être ouvert." }
            return
        }
        session.addInput(input)
        addMicrophoneInput()
        session.commitConfiguration()
        device = chosen
        applyFormat(settings, probe: true)
        publish {
            $0.currentLensID = chosen.uniqueID
            $0.isFront = chosen.position == .front
            $0.installRotation(for: chosen)
        }
    }

    /// Prépare le micro. Le profil Bluetooth « appels » est celui qui porte un micro sans fil.
    func activateAudioSession() {
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(
                .playAndRecord,
                mode: .videoRecording,
                options: [.defaultToSpeaker, .allowBluetooth]
            )
            try audio.setPreferredSampleRate(48_000)
            try audio.setActive(true)
            try audio.setPreferredInput(Self.bluetoothMicrophone(in: audio))
        } catch {
            publish { $0.statusMessage = "Le micro n’a pas pu être préparé. Le son peut manquer." }
        }
    }

    /// Branche le micro sur la session. Sans cette entrée, la vidéo n’a pas de piste son.
    func addMicrophoneInput() {
        let stale = session.inputs.compactMap { $0 as? AVCaptureDeviceInput }.filter { $0.device.hasMediaType(.audio) }
        for input in stale { session.removeInput(input) }
        guard let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(input) else { return }
        session.addInput(input)
    }

    /// Suit le branchement d’un micro Bluetooth tant qu’aucune prise n’est en cours.
    func refreshMicrophoneRoute() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.activateAudioSession()
            if !self.readTools().recording {
                self.session.beginConfiguration()
                self.addMicrophoneInput()
                self.session.commitConfiguration()
            }
            let name = Self.microphoneLabel()
            self.publish { $0.microphoneName = name }
        }
    }

    /// Micro Bluetooth déjà connecté, s’il y en a un.
    static func bluetoothMicrophone(in audio: AVAudioSession) -> AVAudioSessionPortDescription? {
        audio.availableInputs?.first { $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE }
    }

    /// Nom du micro réellement utilisé, pour l’afficher à côté du niveau.
    static func microphoneLabel() -> String {
        guard let port = AVAudioSession.sharedInstance().currentRoute.inputs.first else {
            return "Micro de l’iPhone"
        }
        switch port.portType {
        case .builtInMic:
            return "Micro de l’iPhone"
        default:
            let name = port.portName
                .replacingOccurrences(of: "\u{0000}", with: "")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Micro branché" : String(name.prefix(40))
        }
    }

    /// Liste les objectifs physiques, pas les caméras virtuelles qui basculent toutes seules.
    func discoverDevices() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .builtInUltraWideCamera,
            .builtInTelephotoCamera,
            .builtInTrueDepthCamera
        ]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
    }

    /// Préfère l’objectif avant, puisque le prompteur se lit face à soi.
    func preferredDevice(in devices: [AVCaptureDevice]) -> AVCaptureDevice? {
        if let saved = settings.lensID, let match = devices.first(where: { $0.uniqueID == saved }) {
            return match
        }
        return devices.first { $0.position == .front && $0.deviceType == .builtInTrueDepthCamera }
            ?? devices.first { $0.position == .front }
            ?? devices.first
    }

    /// Nom français stable, plutôt que le nom système qui change avec la langue.
    static func lensTitle(_ device: AVCaptureDevice) -> String {
        switch device.deviceType {
        case .builtInUltraWideCamera:
            return device.position == .front ? "Avant ultra grand-angle" : "Ultra grand-angle"
        case .builtInTelephotoCamera:
            return "Téléobjectif"
        case .builtInTrueDepthCamera:
            return "Avant"
        case .builtInWideAngleCamera:
            return device.position == .front ? "Avant grand-angle" : "Grand-angle"
        default:
            return device.localizedName
        }
    }

    /// Enregistre un réglage déjà copié dans `settings`, puis l’applique au capteur.
    func commitCameraChange(reformat: Bool, part: ChangePart? = nil) {
        SettingsStore.save(settings)
        let snapshot = settings
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if reformat {
                self.applyFormat(snapshot, probe: true)
            } else if let part, let device = self.device {
                self.locked(device) {
                    switch part {
                    case .exposure: self.applyExposure(on: device, settings: snapshot)
                    case .whiteBalance: self.applyWhiteBalance(on: device, settings: snapshot)
                    case .focus: self.applyFocus(on: device, settings: snapshot)
                    }
                }
            }
        }
    }

    /// Choisit le format, la cadence, la couleur, puis réapplique le reste pour ne pas revenir en auto.
    func applyFormat(_ snapshot: CameraSettings, probe: Bool) {
        guard let device else { return }
        let facts = FormatCatalog.facts(for: device)
        let preferTenBit = snapshot.codec.isProRes || snapshot.colorSpace.isLogOrHDR
        guard let chosen = FormatCatalog.choose(
            from: facts,
            bucket: snapshot.resolution,
            fps: snapshot.fps,
            color: snapshot.colorSpace.avSpace,
            preferTenBit422: preferTenBit
        ) else { return }

        session.beginConfiguration()
        locked(device) {
            device.activeFormat = chosen.format
            let duration = supportedDuration(for: snapshot.fps, format: chosen.format)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            let spaces = chosen.format.supportedColorSpaces
            let available = ColorSpaceChoice.supported(by: Array(spaces))
            let actual = ColorSpaceChoice.preferred(snapshot.colorSpace, among: available)
            if spaces.contains(actual.avSpace) {
                device.activeColorSpace = actual.avSpace
            } else if spaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }
            if actual.isLogOrHDR, spaces.contains(actual.avSpace) {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = true
            }
            applyExposure(on: device, settings: snapshot)
            applyWhiteBalance(on: device, settings: snapshot)
            applyFocus(on: device, settings: snapshot)
            applyZoom(on: device, factor: CGFloat(snapshot.zoom))
        }
        if snapshot.codec.isProRes && FormatCatalog.isTenBit422(chosen.format) {
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            ]
        } else {
            videoOutput.videoSettings = nil
        }
        applyStabilization(snapshot.stabilization)
        session.commitConfiguration()
        publishCapabilities(device: device, facts: chosen, snapshot: snapshot)
        if probe, !readTools().recording { probeCodecs() }
    }

    /// Exposition manuelle (angle + ISO) ou auto avec correction.
    func applyExposure(on device: AVCaptureDevice, settings: CameraSettings) {
        if settings.exposureMode == .manual, device.isExposureModeSupported(.custom) {
            let minISO = device.activeFormat.minISO
            let maxISO = device.activeFormat.maxISO
            let iso = CameraMath.clamp(settings.iso, min: minISO, max: maxISO)
            var seconds = CameraMath.shutterSeconds(angle: settings.shutterAngle, fps: settings.fps)
            let minSeconds = device.activeFormat.minExposureDuration.seconds
            let maxSeconds = device.activeFormat.maxExposureDuration.seconds
            if minSeconds.isFinite, minSeconds > 0 { seconds = max(seconds, minSeconds) }
            if maxSeconds.isFinite, maxSeconds > 0 { seconds = min(seconds, maxSeconds) }
            let duration = CMTime(seconds: max(seconds, 0.000_01), preferredTimescale: 1_000_000)
            device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
        } else if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
            let bias = CameraMath.clamp(settings.exposureBias, min: device.minExposureTargetBias, max: device.maxExposureTargetBias)
            device.setExposureTargetBias(bias, completionHandler: nil)
        }
    }

    /// Balance verrouillée sur une température, ou suivi automatique.
    func applyWhiteBalance(on device: AVCaptureDevice, settings: CameraSettings) {
        if settings.whiteBalanceMode == .locked, device.isWhiteBalanceModeSupported(.locked) {
            let temperature = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                temperature: settings.kelvin,
                tint: settings.tint
            )
            let gains = normalizedGains(device.deviceWhiteBalanceGains(for: temperature), device: device)
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
    }

    /// Mise au point continue, ou position bloquée.
    func applyFocus(on device: AVCaptureDevice, settings: CameraSettings) {
        switch settings.focusMode {
        case .continuous:
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        case .manual:
            guard device.isFocusModeSupported(.locked), device.isLockingFocusWithCustomLensPositionSupported else { return }
            device.setFocusModeLocked(lensPosition: CameraMath.clamp(settings.lensPosition, min: 0, max: 1), completionHandler: nil)
        }
    }

    /// Zoom optique puis numérique, jamais au-delà de ce que l’objectif accepte.
    func applyZoom(on device: AVCaptureDevice, factor: CGFloat) {
        let minZoom = device.minAvailableVideoZoomFactor
        let maxZoom = device.maxAvailableVideoZoomFactor
        guard maxZoom >= minZoom else { return }
        device.videoZoomFactor = CameraMath.clamp(factor, min: minZoom, max: maxZoom)
    }

    /// Stabilisation sur la sortie vidéo seulement. Coupée, l’image n’est pas rognée.
    func applyStabilization(_ enabled: Bool) {
        guard let connection = videoOutput.connection(with: .video) else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        if connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
        }
        guard connection.isVideoStabilizationSupported else { return }
        connection.preferredVideoStabilizationMode = enabled ? .standard : .off
    }

    /// Durée d’image demandée, ou la plus proche que le format accepte vraiment.
    func supportedDuration(for fps: Double, format: AVCaptureDevice.Format) -> CMTime {
        let wanted = CameraMath.frameDuration(for: fps)
        for range in format.videoSupportedFrameRateRanges {
            let afterMin = CMTimeCompare(wanted, range.minFrameDuration) >= 0
            let beforeMax = CMTimeCompare(wanted, range.maxFrameDuration) <= 0
            if afterMin && beforeMax { return wanted }
        }
        return format.videoSupportedFrameRateRanges.first?.minFrameDuration ?? wanted
    }

    /// Ramène les gains dans la plage légale. En dehors, l’appel système plante.
    func normalizedGains(
        _ gains: AVCaptureDevice.WhiteBalanceGains,
        device: AVCaptureDevice
    ) -> AVCaptureDevice.WhiteBalanceGains {
        let maxGain = device.maxWhiteBalanceGain
        func unit(_ value: Float) -> Float {
            guard value.isFinite else { return 1 }
            return CameraMath.clamp(value, min: 1, max: maxGain)
        }
        return AVCaptureDevice.WhiteBalanceGains(
            redGain: unit(gains.redGain),
            greenGain: unit(gains.greenGain),
            blueGain: unit(gains.blueGain)
        )
    }

    /// Verrouille la configuration. Le bloc doit seulement écrire des valeurs déjà bornées.
    func locked(_ device: AVCaptureDevice, _ body: () -> Void) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            body()
        } catch {
            publish { $0.errorMessage = "Ce réglage est refusé par l’objectif." }
        }
    }

    /// Copie vers l’écran ce que le format choisi permet vraiment.
    func publishCapabilities(device: AVCaptureDevice, facts: FormatFacts, snapshot: CameraSettings) {
        let rates = FormatCatalog.frameRates(for: facts.format)
        let buckets = FormatCatalog.availableBuckets(FormatCatalog.facts(for: device), fps: snapshot.fps)
        let colors = ColorSpaceChoice.supported(by: facts.colorSpaces)
        let minISO = device.activeFormat.minISO
        let maxISO = device.activeFormat.maxISO
        publish {
            $0.availableRates = rates.isEmpty ? [snapshot.fps] : rates
            $0.availableBuckets = buckets.isEmpty ? [snapshot.resolution] : buckets
            $0.availableColors = colors.isEmpty ? [.sdr] : colors
            $0.isoMin = minISO
            $0.isoMax = maxISO
            $0.iso = CameraMath.clamp($0.iso, min: minISO, max: maxISO)
            $0.zoomMin = Float(device.minAvailableVideoZoomFactor)
            $0.zoomMax = Float(device.maxAvailableVideoZoomFactor)
            $0.canManualExposure = device.isExposureModeSupported(.custom)
            $0.canManualFocus = device.isLockingFocusWithCustomLensPositionSupported
            $0.frameSize = "\(facts.width)×\(facts.height)"
            $0.pixelWidth = facts.width
            $0.pixelHeight = facts.height
            $0.apertureLabel = Self.apertureText(device.lensAperture)
            if !$0.availableColors.contains($0.colorSpace) {
                let fallback = ColorSpaceChoice.preferred($0.colorSpace, among: $0.availableColors)
                $0.colorSpace = fallback
                $0.settings.colorSpace = fallback
                SettingsStore.save($0.settings)
            }
            let log = $0.colorSpace.isLogOrHDR
            $0.updateTools { $0.gradeLog = log }
            $0.refreshEstimate(width: facts.width, height: facts.height)
        }
    }

    /// Ouverture fixe de l’objectif, affichée comme sur un boîtier. Vide si le capteur ne la donne pas.
    static func apertureText(_ value: Float) -> String {
        guard value.isFinite, value > 0.5, value < 64 else { return "" }
        let number = String(format: "%.1f", locale: Locale(identifier: "fr_FR"), value)
        return "f/\(number)"
    }

    /// Interroge le système pour savoir quels codecs ce format peut vraiment écrire.
    func probeCodecs() {
        let probe = AVCaptureMovieFileOutput()
        session.beginConfiguration()
        let added = session.canAddOutput(probe)
        if added { session.addOutput(probe) }
        session.commitConfiguration()
        let found = probe.availableVideoCodecTypes.compactMap(Self.codecChoice(from:))
        if added {
            session.beginConfiguration()
            session.removeOutput(probe)
            session.commitConfiguration()
        }
        let ordered = VideoCodecChoice.allCases.filter { found.contains($0) }
        publish {
            guard !ordered.isEmpty else { return }
            $0.supportedCodecs = ordered
            if !ordered.contains($0.codec) {
                let fallback = ordered.contains(.hevc) ? VideoCodecChoice.hevc : ordered[0]
                $0.codec = fallback
                $0.settings.codec = fallback
                SettingsStore.save($0.settings)
            }
            $0.refreshEstimate(width: $0.pixelWidth, height: $0.pixelHeight)
        }
    }

    /// Traduit un codec système vers le choix affiché. Les codecs inconnus sont ignorés.
    static func codecChoice(from type: AVVideoCodecType) -> VideoCodecChoice? {
        switch type {
        case .h264: return .h264
        case .hevc: return .hevc
        case .proRes422Proxy: return .proResProxy
        case .proRes422LT: return .proResLT
        case .proRes422: return .proRes422
        case .proRes422HQ: return .proResHQ
        default: return nil
        }
    }

    /// Lit l’exposition actuelle et la fige, pour que l’image arrête de pomper.
    func lockMeasured(fps: Double) {
        guard let device else {
            publish { $0.isMeasuring = false }
            return
        }
        let seconds = device.exposureDuration.seconds
        let measuredISO = device.iso
        let gains = normalizedGains(device.deviceWhiteBalanceGains, device: device)
        let temperature = device.temperatureAndTintValues(for: gains)
        guard measuredISO.isFinite, measuredISO > 0, seconds.isFinite, seconds > 0 else {
            publish { $0.isMeasuring = false }
            return
        }
        let angle = CameraMath.shutterAngle(seconds: seconds, fps: fps)
        let kelvin = CameraMath.clamp(temperature.temperature, min: 2500, max: 10_000)
        let tint = CameraMath.clamp(temperature.tint, min: -50, max: 50)
        var manual = CameraSettings()
        manual.fps = fps
        manual.exposureMode = .manual
        manual.shutterAngle = angle
        manual.iso = measuredISO
        var white = CameraSettings()
        white.whiteBalanceMode = .locked
        white.kelvin = kelvin
        white.tint = tint
        locked(device) {
            self.applyExposure(on: device, settings: manual)
            self.applyWhiteBalance(on: device, settings: white)
        }
        publish {
            $0.shutterAngle = angle
            $0.iso = measuredISO
            $0.kelvin = kelvin
            $0.tint = tint
            $0.exposureMode = .manual
            $0.whiteBalanceMode = .locked
            $0.settings.shutterAngle = angle
            $0.settings.iso = measuredISO
            $0.settings.kelvin = kelvin
            $0.settings.tint = tint
            $0.settings.exposureMode = .manual
            $0.settings.whiteBalanceMode = .locked
            $0.settings.didMeasureOnce = true
            SettingsStore.save($0.settings)
            $0.isMeasuring = false
            $0.statusMessage = "Exposition et balance verrouillées."
        }
    }

    /// Surveille l’orientation réelle du capteur, y compris les caméras avant récentes.
    func installRotation(for device: AVCaptureDevice) {
        rotationObservations.forEach { $0.invalidate() }
        rotationObservations.removeAll()
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        self.coordinator = coordinator
        applyPreviewAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
        captureAngle = coordinator.videoRotationAngleForHorizonLevelCapture
        rotationObservations.append(coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] sender, _ in
            self?.applyPreviewAngle(sender.videoRotationAngleForHorizonLevelPreview)
        })
        rotationObservations.append(coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] sender, _ in
            let angle = sender.videoRotationAngleForHorizonLevelCapture
            DispatchQueue.main.async { self?.captureAngle = angle }
        })
    }

    /// Tourne la visée et la remet en miroir si c’est la caméra avant.
    func applyPreviewAngle(_ angle: CGFloat) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.applyPreviewAngle(angle) }
            return
        }
        previewAngle = angle
        let mirrored = isFront
        updateTools {
            $0.previewAngle = angle
            $0.mirror = mirrored
        }
        previewView?.setPreview(angle: angle, mirrored: mirrored)
    }

    /// Envoie une copie réduite et colorée à l’écran. L’image écrite dans le fichier reste celle du capteur.
    func scheduleLook(_ sampleBuffer: CMSampleBuffer, tools: ToolState) {
        guard tools.look == .teal else { return }
        lookLock.lock()
        if lookPending {
            lookLock.unlock()
            return
        }
        lookPending = true
        lookLock.unlock()
        let angle = tools.previewAngle
        let mirror = tools.mirror
        let logEncoded = tools.gradeLog
        lookQueue.async { [weak self] in
            let image = self?.lookRenderer.image(
                from: sampleBuffer,
                angle: angle,
                mirror: mirror,
                logEncoded: logEncoded
            )
            self?.lookLock.lock()
            self?.lookPending = false
            self?.lookLock.unlock()
            guard let image else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.look == .teal else {
                    self.previewView?.showGraded(nil)
                    return
                }
                self.previewView?.showGraded(image)
            }
        }
    }

    /// Affiche l’ISO, l’obturation et la balance réellement mesurés tant qu’ils sont en auto.
    func noteLiveMeters() {
        let now = Date()
        guard now.timeIntervalSince(lastLiveNote) > 0.35 else { return }
        guard let device else { return }
        lastLiveNote = now
        let liveISO = device.iso
        let seconds = device.exposureDuration.seconds
        let rate = fps
        guard liveISO.isFinite, seconds.isFinite, seconds > 0, rate > 1 else { return }
        let liveAngle = CameraMath.shutterAngle(seconds: seconds, fps: rate)
        let gains = device.deviceWhiteBalanceGains
        guard gains.redGain.isFinite, gains.greenGain.isFinite, gains.blueGain.isFinite,
              gains.redGain > 0, gains.greenGain > 0, gains.blueGain > 0 else { return }
        let temperature = device.temperatureAndTintValues(for: gains)
        publish { controller in
            guard !controller.isMeasuring else { return }
            if controller.exposureMode == .auto {
                controller.iso = CameraMath.clamp(liveISO, min: controller.isoMin, max: controller.isoMax)
                controller.shutterAngle = CameraMath.clamp(liveAngle, min: 1, max: 360)
            }
            if controller.whiteBalanceMode == .auto {
                controller.kelvin = CameraMath.clamp(temperature.temperature, min: 2500, max: 10_000)
                controller.tint = CameraMath.clamp(temperature.tint, min: -50, max: 50)
            }
        }
    }

    /// Traite une image : écriture si une prise est en cours, puis outils un cadre sur quatre.
    func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        let state = readTools()
        if state.recording { recorder.appendVideo(sampleBuffer) }
        scheduleLook(sampleBuffer, tools: state)
        noteLiveMeters()
        frameSkip += 1
        guard frameSkip % 4 == 0 else { return }
        guard state.zebras || state.peaking || state.histogram else { return }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard let analysis = FrameAnalyzer.analyze(
            buffer,
            zebras: state.zebras,
            zebraIRE: state.zebraIRE,
            peaking: state.peaking
        ) else { return }
        publish {
            $0.histogram = state.histogram ? analysis.histogram : []
            $0.zebraImage = state.zebras ? analysis.zebras : nil
            $0.peakingImage = state.peaking ? analysis.peaking : nil
        }
    }

    /// Traite le son : gain, niveaux, puis écriture. Le tampon d’origine n’est pas modifié.
    func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        let state = readTools()
        let processed = AudioProcessor.process(sampleBuffer, gainDecibels: state.gainDB)
        if state.recording { recorder.appendAudio(processed.0) }
        let now = Date()
        guard now.timeIntervalSince(lastMeter) > 0.08 else { return }
        lastMeter = now
        let levels = processed.1
        publish {
            $0.audioLeft = levels.left
            $0.audioRight = levels.right
            $0.audioClipping = levels.clipping
        }
    }

    /// Met à jour le code temporel pendant la prise.
    func startClock() {
        recordingStartedAt = Date()
        recordingTimer?.invalidate()
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let start = self.recordingStartedAt else { return }
            self.timecode = CameraMath.timecode(seconds: Date().timeIntervalSince(start), fps: self.fps)
        }
    }

    /// Refuse une prise s’il reste trop peu de place. Le ProRes est prévenu plus tôt.
    func ensureDiskSpace() -> Bool {
        guard let folder = try? VideoRecorder.prisesFolder(), let free = VideoRecorder.freeBytes(at: folder) else {
            return true
        }
        if free < 200_000_000 {
            errorMessage = "Moins de 200 Mo libres. Libère de la place avant de filmer."
            return false
        }
        if codec.isProRes, free < 1_000_000_000 {
            statusMessage = "Moins d’un giga libre. Une prise ProRes peut s’arrêter toute seule."
        }
        return true
    }

    /// Recalcule le poids approximatif d’une minute, pour l’afficher avant d’enregistrer.
    func refreshEstimate(width: Int, height: Int) {
        let bits = codec.isProRes
            ? CameraMath.proResBitrate(width: width, height: height, fps: fps, codec: codec)
            : CameraMath.videoBitrate(bucket: resolution, fps: fps, quality: quality)
        megabytesPerMinute = CameraMath.megabytesPerMinute(videoBitsPerSecond: bits)
    }

    /// Annule une mesure en cours pour ne pas écraser un réglage que l’on vient de toucher.
    func cancelMeasure() {
        _ = bumpMeasure()
        if isMeasuring { isMeasuring = false }
    }

    /// Incrémente le jeton de mesure et retourne la nouvelle valeur.
    func bumpMeasure() -> Int {
        measureLock.lock()
        defer { measureLock.unlock() }
        measureToken += 1
        return measureToken
    }

    /// Lit le jeton de mesure. S’il a changé, le verrouillage automatique est abandonné.
    func currentMeasure() -> Int {
        measureLock.lock()
        defer { measureLock.unlock() }
        return measureToken
    }

    /// Modifie les drapeaux lus par les files caméra et micro.
    func updateTools(_ body: (inout ToolState) -> Void) {
        toolLock.lock()
        body(&tools)
        toolLock.unlock()
    }

    /// Copie les drapeaux. La copie évite de garder le verrou pendant l’analyse.
    func readTools() -> ToolState {
        toolLock.lock()
        defer { toolLock.unlock() }
        return tools
    }

    /// Exécute une mise à jour d’écran sur la file principale.
    func publish(_ body: @escaping (CameraController) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            body(self)
        }
    }
}
