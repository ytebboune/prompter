import AVKit
import SwiftUI
import UIKit

/// Édition du texte. Il est gardé sur le téléphone, et jamais envoyé.
struct ScriptSheet: View {
    @ObservedObject var prompter: TeleprompterModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft)
                .font(.system(size: 20, weight: .semibold))
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(Color.black)
                .navigationTitle("Texte")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("OK") {
                            prompter.updateScript(draft)
                            dismiss()
                        }
                    }
                }
        }
        .preferredColorScheme(.dark)
        .onAppear { draft = prompter.script }
    }
}

/// Réglages de format, de fichier et de prompteur. Les pastilles de l’écran règlent l’exposition.
struct SettingsSheet: View {
    @ObservedObject var camera: CameraController
    @ObservedObject var prompter: TeleprompterModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Objectif") {
                    Picker("Objectif", selection: Binding(get: { camera.currentLensID ?? "" }, set: { camera.selectLens($0) })) {
                        ForEach(camera.lenses) { lens in
                            Text(lens.name).tag(lens.id)
                        }
                    }
                    .disabled(camera.isRecording)
                }
                Section("Image") {
                    picker("Définition", camera.availableBuckets, id: \.self, label: \.label, selection: camera.resolution) {
                        camera.selectResolution($0)
                    }
                    picker("Cadence", camera.availableRates, id: \.self, label: { CameraMath.fpsLabel($0) }, selection: camera.fps) {
                        camera.selectFPS($0)
                    }
                    picker("Couleur", camera.availableColors, id: \.self, label: \.label, selection: camera.colorSpace) {
                        camera.selectColor($0)
                    }
                    if camera.colorSpace.isLogOrHDR {
                        Text("L’image paraît plate. C’est le signal prévu pour l’étalonnage, pas un défaut.")
                            .font(.footnote)
                    }
                    Toggle("Stabilisation", isOn: Binding(get: { camera.stabilization }, set: { camera.selectStabilization($0) }))
                        .disabled(camera.isRecording)
                    Text("Sans stabilisation, le cadre n’est pas rogné. Mieux sur pied.")
                        .font(.footnote)
                }
                .disabled(camera.isRecording)
                Section("Fichier") {
                    picker("Codec", camera.supportedCodecs, id: \.self, label: \.label, selection: camera.codec) {
                        camera.selectCodec($0)
                    }
                    if camera.codec.isProRes {
                        Text("Le débit du ProRes est fixé par le profil. Les fichiers sont lourds.")
                            .font(.footnote)
                    } else {
                        picker("Débit", QualityLevel.allCases, id: \.self, label: \.label, selection: camera.quality) {
                            camera.selectQuality($0)
                        }
                    }
                    picker("Son", AudioFormatChoice.allCases, id: \.self, label: \.label, selection: camera.audioFormat) {
                        camera.selectAudioFormat($0)
                    }
                    Text("Environ \(camera.megabytesPerMinute) Mo par minute. Le texte du prompteur n’est pas dans la vidéo.")
                        .font(.footnote)
                }
                .disabled(camera.isRecording)
                Section("Prompteur") {
                    VStack(alignment: .leading) {
                        Text("Vitesse")
                        Slider(value: Binding(get: { prompter.speed }, set: { prompter.setSpeed($0) }), in: 16...240)
                    }
                    VStack(alignment: .leading) {
                        Text("Taille")
                        Slider(value: Binding(get: { prompter.fontSize }, set: { prompter.setFontSize($0) }), in: 22...72)
                    }
                    VStack(alignment: .leading) {
                        Text("Fond derrière le texte")
                        Slider(value: Binding(get: { prompter.scrim }, set: { prompter.setScrim($0) }), in: 0...0.75)
                    }
                    Toggle("Texte en miroir", isOn: Binding(get: { prompter.mirrored }, set: { prompter.setMirrored($0) }))
                    Toggle("Décompte de 3 secondes", isOn: Binding(get: { prompter.countdown }, set: { prompter.setCountdown($0) }))
                    Toggle("Lancer le texte avec la prise", isOn: Binding(get: { prompter.scrollWithRecord }, set: { prompter.setScrollWithRecord($0) }))
                    Text("Le miroir sert seulement si le téléphone est lu dans une vitre.")
                        .font(.footnote)
                }
                Section("Outils d’aide") {
                    Toggle("Zébras", isOn: Binding(get: { camera.zebras }, set: { camera.selectZebras($0) }))
                    if camera.zebras {
                        VStack(alignment: .leading) {
                            Text("Seuil \(Int(camera.zebraIRE)) IRE")
                            Slider(value: Binding(get: { camera.zebraIRE }, set: { camera.selectZebraIRE($0) }), in: 70...100)
                        }
                    }
                    Toggle("Peaking", isOn: Binding(get: { camera.peaking }, set: { camera.selectPeaking($0) }))
                    Toggle("Histogramme", isOn: Binding(get: { camera.histogramEnabled }, set: { camera.selectHistogram($0) }))
                    Toggle("Grille", isOn: Binding(get: { camera.grid }, set: { camera.selectGrid($0) }))
                    Text("Ces aides restent à l’écran. Elles ne sont pas gravées dans la prise.")
                        .font(.footnote)
                }
                Section("Ce que l’iPhone permet") {
                    Text("Obturation, ISO, balance, mise au point, cadence, couleur, HEVC, H.264 et ProRes quand l’objectif les propose. Apple Log et le ProRes ne sont pas sur tous les iPhone, ni sur la caméra avant.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }

    /// Liste à choix unique branchée sur une méthode du contrôleur, pas sur une valeur libre.
    private func picker<Item: Hashable>(
        _ title: String,
        _ items: [Item],
        id: KeyPath<Item, Item>,
        label: KeyPath<Item, String>,
        selection: Item,
        set: @escaping (Item) -> Void
    ) -> some View {
        Picker(title, selection: Binding(get: { selection }, set: set)) {
            ForEach(items, id: id) { item in
                Text(item[keyPath: label]).tag(item)
            }
        }
    }

    /// Variante quand le libellé n’est pas une propriété, par exemple la cadence.
    private func picker<Item: Hashable>(
        _ title: String,
        _ items: [Item],
        id: KeyPath<Item, Item>,
        label: @escaping (Item) -> String,
        selection: Item,
        set: @escaping (Item) -> Void
    ) -> some View {
        Picker(title, selection: Binding(get: { selection }, set: set)) {
            ForEach(items, id: id) { item in
                Text(label(item)).tag(item)
            }
        }
    }
}

/// Relecture locale de la prise, puis Photos ou partage. Le fichier ne quitte pas l’appareil tout seul.
struct ReviewSheet: View {
    let url: URL
    let save: () -> Void
    let delete: () -> Void
    let close: () -> Void
    @State private var player = AVPlayer()
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VideoPlayer(player: player)
                    .frame(maxHeight: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                Text("Le prompteur n’est pas dans cette vidéo.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Enregistrer dans Photos", action: save)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.amber)
                    .foregroundStyle(.black)
                Button("Partager ou ranger dans Fichiers") { showShare = true }
                    .buttonStyle(.bordered)
                Button("Effacer cette prise", role: .destructive, action: delete)
                Spacer()
            }
            .padding()
            .navigationTitle("Prise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer", action: close)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            guard VideoRecorder.isManagedTake(url) else { return }
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
        }
        .onDisappear { player.pause() }
        .sheet(isPresented: $showShare) {
            if VideoRecorder.isManagedTake(url) {
                ShareSheet(url: url)
            }
        }
    }
}

/// Feuille de partage du système, limitée au fichier de la prise.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
