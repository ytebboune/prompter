import AVFoundation
import Foundation

/// Erreur d’enregistrement montrée telle quelle à l’écran, sans détail interne inutile.
enum RecorderError: LocalizedError {
    case notStarted
    case failed(String)
    case diskFull

    var errorDescription: String? {
        switch self {
        case .notStarted:
            return "La caméra n’a envoyé aucune image. Réessaie."
        case .failed(let message):
            return message
        case .diskFull:
            return "Pas assez de place sur l’iPhone pour cette prise."
        }
    }
}

/// Écrit le flux caméra et micro dans un fichier .mov.
/// Le prompteur n’est pas dans ce flux : seuls les tampons du capteur et du micro y entrent.
final class VideoRecorder {
    private let queue = DispatchQueue(label: "prompteur.recorder")
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var started = false
    private var accepting = false
    private var failed = false
    private var failure: RecorderError?
    private var url: URL?

    /// Prépare un enregistrement. L’écriture commence à la première image, pour un temps de départ juste.
    func start(
        codec: VideoCodecChoice,
        bitrate: Int?,
        audioFormat: AudioFormatChoice,
        transform: CGAffineTransform
    ) throws -> URL {
        let folder = try Self.prisesFolder()
        let destination = folder.appendingPathComponent(Self.fileName())
        queue.sync {
            self.reset()
            self.url = destination
            self.pendingCodec = codec
            self.pendingBitrate = bitrate
            self.pendingAudio = audioFormat
            self.pendingTransform = transform
            self.accepting = true
        }
        return destination
    }

    /// Ajoute une image. Les images en trop sont sautées si l’encodeur est encore occupé.
    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, self.accepting, !self.failed else { return }
            self.appendVideoOnQueue(sampleBuffer)
        }
    }

    /// Ajoute du son déjà gainé. Ignoré tant que la première image n’a pas ouvert le fichier.
    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, self.accepting, self.started, !self.failed,
                  let input = self.audioInput, input.isReadyForMoreMediaData else { return }
            if !input.append(sampleBuffer), self.writer?.status == .failed {
                self.noteFailure()
            }
        }
    }

    /// Ferme le fichier et retourne son adresse, ou une erreur lisible.
    func stop() async -> Result<URL, RecorderError> {
        await withCheckedContinuation { continuation in
            queue.async {
                self.accepting = false
                guard let writer = self.writer, let url = self.url else {
                    let error = self.failure ?? .notStarted
                    self.reset()
                    continuation.resume(returning: .failure(error))
                    return
                }
                guard self.started, !self.failed else {
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: url)
                    let error = self.failure ?? .notStarted
                    self.reset()
                    continuation.resume(returning: .failure(error))
                    return
                }
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                writer.finishWriting {
                    self.queue.async {
                        self.reset()
                        if writer.status == .completed {
                            continuation.resume(returning: .success(url))
                        } else {
                            try? FileManager.default.removeItem(at: url)
                            let message = writer.error?.localizedDescription ?? "L’enregistrement s’est interrompu."
                            continuation.resume(returning: .failure(.failed(Self.short(message))))
                        }
                    }
                }
            }
        }
    }

    private var pendingCodec: VideoCodecChoice = .hevc
    private var pendingBitrate: Int?
    private var pendingAudio: AudioFormatChoice = .aac
    private var pendingTransform: CGAffineTransform = .identity

    /// Crée l’encodeur à la première image, avec les vraies dimensions du tampon.
    private func appendVideoOnQueue(_ sampleBuffer: CMSampleBuffer) {
        if writer == nil {
            guard setupWriter(with: sampleBuffer) else {
                failed = true
                failure = .failed("Ce codec n’est pas disponible avec cet objectif. Essaie HEVC.")
                return
            }
        }
        guard let writer else { return }
        if !started {
            guard writer.startWriting() else {
                failed = true
                let message = writer.error?.localizedDescription ?? "Ce codec n’est pas disponible avec cet objectif."
                failure = .failed(Self.short(message))
                return
            }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            started = true
        }
        guard writer.status == .writing, let input = videoInput, input.isReadyForMoreMediaData else { return }
        if !input.append(sampleBuffer) {
            noteFailure()
        }
    }

    /// Mémorise le premier échec d’écriture pour l’afficher à l’arrêt.
    private func noteFailure() {
        guard !failed else { return }
        failed = true
        let message = writer?.error?.localizedDescription ?? "L’enregistrement s’est interrompu."
        failure = .failed(Self.short(message))
    }

    /// Construit le fichier et les pistes. Le ProRes n’accepte pas de débit imposé.
    private func setupWriter(with sampleBuffer: CMSampleBuffer) -> Bool {
        guard let url, let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return false }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        guard dimensions.width > 0, dimensions.height > 0 else { return false }
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            writer.shouldOptimizeForNetworkUse = false
            let videoSettings = videoSettings(
                codec: pendingCodec,
                width: Int(dimensions.width),
                height: Int(dimensions.height),
                bitrate: pendingBitrate
            )
            let videoInput = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: videoSettings,
                sourceFormatHint: format
            )
            videoInput.expectsMediaDataInRealTime = true
            videoInput.transform = pendingTransform
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings(pendingAudio))
            audioInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { return false }
            writer.add(videoInput)
            writer.add(audioInput)
            self.writer = writer
            self.videoInput = videoInput
            self.audioInput = audioInput
            return true
        } catch {
            return false
        }
    }

    /// Réglages vidéo. Aucune clé de débit pour le ProRes : son débit est fixé par le profil.
    private func videoSettings(
        codec: VideoCodecChoice,
        width: Int,
        height: Int,
        bitrate: Int?
    ) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: codec.avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        if !codec.isProRes, let bitrate {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoAllowFrameReorderingKey: true,
                AVVideoMaxKeyFrameIntervalKey: 60
            ]
        }
        return settings
    }

    /// Réglages son. Une piste, 48 kHz. L’encodeur convertit ce que le micro fournit.
    private func audioSettings(_ format: AudioFormatChoice) -> [String: Any] {
        switch format {
        case .aac:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 192_000
            ]
        case .pcm:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        }
    }

    /// Oublie l’encodeur en cours. Le fichier, lui, reste sur le disque si l’écriture a réussi.
    private func reset() {
        writer = nil
        videoInput = nil
        audioInput = nil
        started = false
        accepting = false
        failed = false
        failure = nil
        url = nil
    }

    /// Dossier des prises, dans le conteneur de l’app, visible dans Fichiers.
    static func prisesFolder() throws -> URL {
        let documents = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folder = documents.appendingPathComponent("Prises", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder
    }

    /// Nom de fichier issu de la date, jamais du texte du prompteur.
    static func fileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "prise-\(formatter.string(from: Date())).mov"
    }

    /// Espace libre en octets, ou nil si le système ne le dit pas.
    static func freeBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Vérifie que l’adresse est une prise de l’app, dans Prises ou dans le dossier choisi.
    static func isManagedTake(_ url: URL) -> Bool {
        if let folder = try? prisesFolder(), containsTake(url, in: folder) { return true }
        guard let scope = TakeDestination.open() else { return false }
        defer { scope.close() }
        return containsTake(url, in: scope.url)
    }

    /// Vrai seulement pour un .mov directement dans ce dossier, pas à côté ni au-dessus.
    static func containsTake(_ url: URL, in folder: URL) -> Bool {
        let name = url.lastPathComponent
        guard isGeneratedName(name) else { return false }
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        return file.deletingLastPathComponent().path == root.path
    }

    /// Le nom vient de la date. Un nom fourni par ailleurs est refusé.
    static func isGeneratedName(_ name: String) -> Bool {
        guard name.count < 40, !name.contains("/"), !name.contains("..") else { return false }
        guard name.hasPrefix("prise-"), name.lowercased().hasSuffix(".mov") else { return false }
        let stem = String(name.dropLast(4))
        let parts = stem.split(separator: "-")
        guard parts.count == 5 || parts.count == 6 else { return false }
        guard parts[0] == "prise" else { return false }
        guard parts[1].count == 4, parts[2].count == 2, parts[3].count == 2, parts[4].count == 6 else { return false }
        guard parts[1...4].allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return false }
        if parts.count == 6 {
            guard (1...2).contains(parts[5].count), parts[5].allSatisfy(\.isNumber) else { return false }
        }
        return true
    }

    /// Raccourcit un message système trop long pour le bandeau.
    static func short(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 180 else { return trimmed }
        return String(trimmed.prefix(180)) + "…"
    }
}

/// Résultat d’une copie : le fichier à relire, un message, et l’accès au disque s’il est dehors.
struct PlacedTake: @unchecked Sendable {
    var url: URL
    var notice: String?
    var access: ScopedFolder?
}

/// Garde ouvert l’accès au dossier choisi le temps de copier ou de relire.
final class ScopedFolder: @unchecked Sendable {
    let url: URL
    private var open: Bool

    init(url: URL) {
        self.url = url
        open = true
    }

    /// Rend l’accès. Un second appel ne fait rien.
    func close() {
        guard open else { return }
        open = false
        url.stopAccessingSecurityScopedResource()
    }

    deinit { close() }
}

/// Dossier des vidéos choisi dans Fichiers, y compris un disque branché à l’iPhone.
enum TakeDestination {
    private static let bookmarkKey = "prompteur.cam.takeFolder.v1"
    private static let nameKey = "prompteur.cam.takeFolderName.v1"
    static let localTitle = "iPhone, dossier Prises"
    private static let maxBookmarkBytes = 64_000

    /// Nom affiché. Ce n’est jamais utilisé comme chemin.
    static var displayName: String {
        guard hasChoice else { return localTitle }
        return savedName() ?? "Dossier choisi"
    }

    /// Vrai quand un dossier extérieur a été mémorisé.
    static var hasChoice: Bool {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return false }
        return data.count > 0 && data.count <= maxBookmarkBytes
    }

    /// Mémorise le dossier renvoyé par le sélecteur du système.
    static func remember(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile)
        }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        guard bookmark.count <= maxBookmarkBytes else { throw CocoaError(.fileWriteUnknown) }
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        UserDefaults.standard.set(cleanName(FileManager.default.displayName(atPath: url.path)), forKey: nameKey)
    }

    /// Oublie le dossier extérieur. Les prises suivantes restent sur l’iPhone.
    static func clear() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: nameKey)
    }

    /// Rouvre le dossier choisi. Nil si le disque est absent ou si le signet est illisible.
    static func open() -> ScopedFolder? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey), data.count <= maxBookmarkBytes else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        guard url.startAccessingSecurityScopedResource() else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            url.stopAccessingSecurityScopedResource()
            return nil
        }
        if stale, let refreshed = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
           refreshed.count <= maxBookmarkBytes {
            UserDefaults.standard.set(refreshed, forKey: bookmarkKey)
        }
        return ScopedFolder(url: url)
    }

    /// Copie une prise locale vers le dossier choisi. En cas d’échec, l’original reste sur l’iPhone.
    static func place(local: URL) -> PlacedTake {
        guard let appFolder = try? VideoRecorder.prisesFolder(), VideoRecorder.containsTake(local, in: appFolder) else {
            return PlacedTake(url: local, notice: nil, access: nil)
        }
        guard hasChoice else { return PlacedTake(url: local, notice: nil, access: nil) }
        guard let scope = open() else {
            return PlacedTake(
                url: local,
                notice: "Le disque n’est pas accessible. La prise reste dans l’iPhone, dossier Prises.",
                access: nil
            )
        }
        let target = uniqueFile(named: local.lastPathComponent, in: scope.url)
        guard VideoRecorder.containsTake(target, in: scope.url),
              !FileManager.default.fileExists(atPath: target.path) else {
            scope.close()
            return PlacedTake(url: local, notice: "La copie a été refusée. La prise reste dans l’iPhone.", access: nil)
        }
        if let free = VideoRecorder.freeBytes(at: scope.url),
           let size = try? local.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           Int64(size) + 20_000_000 > free {
            scope.close()
            return PlacedTake(url: local, notice: "Le disque n’a plus assez de place. La prise reste dans l’iPhone.", access: nil)
        }
        do {
            try FileManager.default.copyItem(at: local, to: target)
            let copied = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard copied > 0 else { throw CocoaError(.fileWriteUnknown) }
            try? FileManager.default.removeItem(at: local)
            return PlacedTake(url: target, notice: "Prise copiée dans \(displayName).", access: scope)
        } catch {
            if FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.removeItem(at: target)
            }
            scope.close()
            return PlacedTake(url: local, notice: "La copie vers le disque a échoué. La prise reste dans l’iPhone.", access: nil)
        }
    }

    /// Nom visible, une seule ligne, sans servir de chemin.
    private static func savedName() -> String? {
        guard let raw = UserDefaults.standard.string(forKey: nameKey) else { return nil }
        let name = cleanName(raw)
        return name.isEmpty ? nil : name
    }

    /// Enlève les sauts de ligne et borne le libellé.
    private static func cleanName(_ raw: String) -> String {
        let flat = raw
            .replacingOccurrences(of: "\u{0000}", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(80))
    }

    /// Évite d’écraser une prise déjà présente dans le dossier choisi.
    private static func uniqueFile(named name: String, in folder: URL) -> URL {
        guard VideoRecorder.isGeneratedName(name) else {
            return folder.appendingPathComponent(VideoRecorder.fileName())
        }
        var candidate = folder.appendingPathComponent(name)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path), suffix < 100 {
            let stem = String(name.dropLast(4))
            candidate = folder.appendingPathComponent("\(stem)-\(suffix).mov")
            suffix += 1
        }
        return candidate
    }
}
