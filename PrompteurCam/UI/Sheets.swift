import AVKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Édition du texte, avec un titre et la liste des textes déjà gardés.
struct ScriptSheet: View {
    @ObservedObject var prompter: TeleprompterModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var draft = ""
    @State private var editingID: UUID?

    var body: some View {
        NavigationStack {
            List {
                Section("Ce texte") {
                    TextField("Titre", text: titleBinding)
                        .font(.headline)
                    TextEditor(text: draftBinding)
                        .font(.system(size: 20, weight: .semibold))
                        .frame(minHeight: 180)
                        .scrollContentBackground(.hidden)
                }
                Section {
                    if prompter.library.isEmpty {
                        Text("Aucun texte enregistré.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(prompter.library) { item in
                        Button {
                            select(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if item.id == editingID {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.amber)
                                    }
                                }
                                Text(excerpt(item.body))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                Text(item.updatedAt, style: .date)
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: remove)
                } header: {
                    Text("Mémoire")
                } footer: {
                    Text("Touche un titre pour l’afficher. Glisse-le vers la gauche pour l’effacer. Rien ne quitte le téléphone.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .navigationTitle("Textes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer", action: save)
                        .fontWeight(.semibold)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Nouveau texte", action: newDraft)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: loadCurrent)
    }

    /// Le titre saisi est borné tout de suite, pour ne pas dépasser ce qui sera stocké.
    private var titleBinding: Binding<String> {
        Binding(
            get: { title },
            set: { title = ScriptLibrary.clipTitleInput($0) }
        )
    }

    /// Le corps est borné pendant la frappe, pour rester dans la limite du prompteur.
    private var draftBinding: Binding<String> {
        Binding(
            get: { draft },
            set: { draft = String($0.replacingOccurrences(of: "\u{0000}", with: "").prefix(40_000)) }
        )
    }

    /// Reprend le texte affiché à l’écran dans le formulaire.
    private func loadCurrent() {
        title = prompter.title
        draft = prompter.script
        editingID = prompter.activeID
    }

    /// Charge un ancien texte dans le formulaire et sur le prompteur.
    private func select(_ item: SavedScript) {
        title = item.title
        draft = item.body
        editingID = item.id
        prompter.use(item)
    }

    /// Vide le formulaire. Le texte à l’écran ne change qu’au prochain enregistrement.
    private func newDraft() {
        title = ""
        draft = ""
        editingID = nil
    }

    /// Range le texte sous son titre, l’affiche, puis ferme la feuille.
    private func save() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        prompter.remember(title: title, body: draft, id: editingID)
        dismiss()
    }

    /// Retire les lignes demandées. Si c’était le texte en cours d’édition, le prochain enregistrement en crée un nouveau.
    private func remove(_ offsets: IndexSet) {
        let removed = Set(offsets.map { prompter.library[$0].id })
        prompter.deleteScripts(at: offsets)
        if let editingID, removed.contains(editingID) { self.editingID = nil }
    }

    /// Première ligne, raccourcie, pour reconnaître un texte dans la liste.
    private func excerpt(_ body: String) -> String {
        let line = body
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let line else { return "Texte vide" }
        return line.count > 80 ? String(line.prefix(80)) + "…" : line
    }
}

/// Réglages de format, de fichier et de prompteur. Les pastilles de l’écran règlent l’exposition.
struct SettingsSheet: View {
    @ObservedObject var camera: CameraController
    @ObservedObject var prompter: TeleprompterModel
    @State private var showFolderPicker = false
    @State private var showCubePicker = false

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
                    picker("Rendu de la visée", LookChoice.allCases, id: \.self, label: \.label, selection: camera.look) {
                        camera.selectLook($0)
                    }
                    if let title = camera.importedLookTitle {
                        Text(title)
                        Button("Retirer ce rendu", role: .destructive, action: camera.clearImportedLook)
                    }
                    Button("Importer un fichier .cube") { showCubePicker = true }
                    Text("Pour le même rendu : dans l’autre app, exporte Cinema Teal en .cube, puis importe-le ici. Il ne colore que la visée.")
                        .font(.footnote)
                    if camera.colorSpace.isLogOrHDR {
                        Text("Le fichier Log paraît plat dans Photos. C’est le signal prévu pour l’étalonnage.")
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
                Section("Dossier des prises") {
                    Text(camera.takeFolderName)
                    Button("Choisir un dossier ou un disque") { showFolderPicker = true }
                        .disabled(camera.isRecording)
                    if camera.hasCustomTakeFolder {
                        Button("Revenir au dossier de l’iPhone", role: .destructive, action: camera.clearTakeFolder)
                            .disabled(camera.isRecording)
                    }
                    Text("Branche le disque à l’iPhone, puis choisis un dossier. La vidéo est filmée sur l’iPhone, puis copiée. S’il est absent, elle reste dans Prises.")
                        .font(.footnote)
                }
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
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                camera.chooseTakeFolder(url)
            }
        }
        .fileImporter(
            isPresented: $showCubePicker,
            allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                camera.importLookCube(url)
            }
        }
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
    let note: String?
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
                if let note, !note.isEmpty {
                    Text(note)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                }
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
