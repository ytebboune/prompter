import SwiftUI

/// Écran du prompteur seul : texte, fenêtre flottante, départ calé sur l’enregistrement.
struct PrompterScreen: View {
    @StateObject private var prompter = TeleprompterModel()
    @StateObject private var pump = FramePump()
    @StateObject private var window = FloatWindow()
    @Environment(\.scenePhase) private var scenePhase
    @State private var delay = CueDelay.load()
    @State private var showScripts = false
    @State private var notice: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TeleprompterOverlay(model: prompter)
            VStack {
                CueAnchor { source in
                    window.attach(source: source, model: prompter)
                }
                .frame(width: 180, height: 100)
                Spacer()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            if !window.badge.isEmpty {
                Text(window.badge)
                    .font(.system(size: 120, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.amber)
                    .shadow(color: .black, radius: 12)
                    .allowsHitTesting(false)
            }

            VStack(spacing: 12) {
                Spacer()
                if let notice {
                    Text(notice)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                }
                controls
            }
            .padding(16)
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: appear)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { window.noteBackground() }
        }
        .sheet(isPresented: $showScripts, onDismiss: { window.matchScreen() }) {
            PrompterScripts(prompter: prompter)
        }
    }

    /// Réglages du départ et les deux boutons : fenêtre, puis prise.
    private var controls: some View {
        VStack(spacing: 12) {
            sliderRow(
                "Vitesse",
                value: prompter.speed,
                range: 16...240,
                change: prompter.setSpeed
            )
            sliderRow(
                "Taille",
                value: prompter.fontSize,
                range: 22...72,
                change: prompter.setFontSize
            )
            HStack {
                Text("Décalage")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                ForEach(CueDelay.choices, id: \.self) { value in
                    Button("\(value)s") { choose(value) }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(delay == value ? .black : .white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(delay == value ? Theme.amber : Color.white.opacity(0.16), in: Capsule())
                }
            }
            Text("Une fois, dans Raccourcis, crée « \(RecordCue.shortcutName) » avec l’action Blackmagic Camera : Start Record.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                cueButton("Phrase précédente", system: "backward.fill") {
                    prompter.jumpSentences(-1)
                    window.matchScreen()
                }
                cueButton(
                    window.isReading || prompter.isPlaying ? "Pause" : "Lecture",
                    system: window.isReading || prompter.isPlaying ? "pause.fill" : "play.fill"
                ) {
                    if window.isReading || prompter.isPlaying {
                        prompter.pause()
                        window.followPlayback(false)
                    } else {
                        prompter.play()
                        window.followPlayback(true)
                    }
                }
                cueButton("Phrase suivante", system: "forward.fill") {
                    prompter.jumpSentences(1)
                    window.matchScreen()
                }
                cueButton("Début", system: "backward.end.fill") {
                    prompter.restart()
                    window.followPlayback(false)
                    window.matchScreen()
                }
            }
            HStack(spacing: 8) {
                smallButton("Textes", system: "list.bullet") { showScripts = true }
                smallButton(window.isOpen ? "Fermer" : "Fenêtre", system: window.isOpen ? "pip.exit" : "pip.enter") {
                    toggleWindow()
                }
            }
            Button(action: launch) {
                Text("Lancer la prise")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Theme.amber, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Lancer l’enregistrement et le texte")
        }
        .padding(14)
        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 22))
    }

    /// Curseur borné. La valeur affichée est celle réellement mémorisée.
    private func sliderRow(
        _ title: String,
        value: Double,
        range: ClosedRange<Double>,
        change: @escaping (Double) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 62, alignment: .leading)
            Slider(value: Binding(get: { value }, set: change), in: range)
                .tint(Theme.amber)
            Text("\(Int(value.rounded()))")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .monospacedDigit()
                .frame(width: 32, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }

    /// Bouton rond pour déplacer le texte : phrase précédente, lecture, phrase suivante, début.
    private func cueButton(_ title: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Color.white.opacity(0.16), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// Petit bouton du bas.
    private func smallButton(_ title: String, system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: system)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// Mémorise le nombre de secondes entre l’ordre et le départ du texte.
    private func choose(_ value: Int) {
        delay = value
        CueDelay.save(value)
    }

    /// Branche le défilement et les messages de la fenêtre.
    private func appear() {
        UIApplication.shared.isIdleTimerDisabled = true
        pump.onFrame = { prompter.advance($0) }
        pump.start()
        window.onNotice = { notice = $0 }
    }

    /// Ouvre ou ferme la fenêtre. Le texte attend le décompte.
    private func toggleWindow() {
        if window.isOpen {
            window.close()
            return
        }
        window.arm()
    }

    /// Démarre le décompte et demande à Blackmagic Camera d’enregistrer.
    private func launch() {
        window.launch()
    }
}

/// Édition du texte et liste de ceux déjà gardés sur le téléphone.
private struct PrompterScripts: View {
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

    /// Le titre reste sur une ligne et dans la limite stockée.
    private var titleBinding: Binding<String> {
        Binding(get: { title }, set: { title = ScriptLibrary.clipTitleInput($0) })
    }

    /// Le corps est borné pendant la frappe.
    private var draftBinding: Binding<String> {
        Binding(
            get: { draft },
            set: { draft = String($0.replacingOccurrences(of: "\u{0000}", with: "").prefix(40_000)) }
        )
    }

    /// Reprend le texte affiché dans le formulaire.
    private func loadCurrent() {
        title = prompter.title
        draft = prompter.script
        editingID = prompter.activeID
    }

    /// Affiche un texte déjà gardé.
    private func select(_ item: SavedScript) {
        title = item.title
        draft = item.body
        editingID = item.id
        prompter.use(item)
    }

    /// Vide le formulaire. Le texte à l’écran ne change qu’à l’enregistrement.
    private func newDraft() {
        title = ""
        draft = ""
        editingID = nil
    }

    /// Garde le texte sur le téléphone et l’affiche.
    private func save() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        prompter.remember(title: title, body: draft, id: editingID)
        dismiss()
    }

    /// Retire les textes demandés. Un glissement vers la gauche suffit.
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
