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
            if !input.append(sampleBuffer) {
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

    /// Vérifie que l’adresse est bien une prise créée par l’app, pas un chemin arbitraire.
    static func isManagedTake(_ url: URL) -> Bool {
        guard let folder = try? prisesFolder() else { return false }
        let folderPath = folder.standardizedFileURL.path
        let filePath = url.standardizedFileURL.path
        return filePath.hasPrefix(folderPath + "/") && url.pathExtension.lowercased() == "mov"
    }

    /// Raccourcit un message système trop long pour le bandeau.
    private static func short(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 180 else { return trimmed }
        return String(trimmed.prefix(180)) + "…"
    }
}
