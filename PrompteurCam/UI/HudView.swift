import SwiftUI

/// Pastille de réglage. Le titre est petit, la valeur est celle qu’on lit en tournant.
struct HudChip: View {
    let title: String
    let value: String
    let detail: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                Text(value)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .monospacedDigit()
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
            .background(active ? Theme.amber.opacity(0.28) : Theme.chip, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
        }
        .buttonStyle(ChipPressStyle())
    }
}

/// Assombrit la pastille pendant le toucher, pour que l’appui se voie.
private struct ChipPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// Crête-mètre stéréo. Le rouge signale un écrêtage après le gain.
struct AudioMeter: View {
    let left: Float
    let right: Float
    let clipping: Bool
    var microphone = "Micro de l’iPhone"

    var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 3) {
                bar(left)
                bar(right)
            }
            Text(clipping ? "CLIP" : "SON")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(clipping ? Theme.rec : Theme.muted)
                .frame(width: 32, alignment: .leading)
            Text(microphone)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(clipping ? "Son saturé, \(microphone)" : "Niveau du micro, \(microphone)")
    }

    /// Une barre de 0 à 1. La valeur vient déjà bornée du traitement audio.
    private func bar(_ level: Float) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule()
                    .fill(level > 0.92 ? Theme.rec : Theme.amber)
                    .frame(width: geo.size.width * CGFloat(min(max(level, 0), 1)))
            }
        }
        .frame(height: 5)
    }
}

/// Histogramme de luminance, en bas à droite quand l’outil est actif.
struct HistogramView: View {
    let bins: [Float]

    var body: some View {
        HStack(alignment: .bottom, spacing: 1) {
            ForEach(Array(bins.enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Color.white.opacity(0.85))
                    .frame(height: max(2, CGFloat(value) * 42))
            }
        }
        .padding(6)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Histogramme")
    }
}

/// Grille des tiers. Elle aide le cadrage et n’est pas enregistrée.
struct GridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let width = geo.size.width
                let height = geo.size.height
                for index in 1...2 {
                    let x = width * CGFloat(index) / 3
                    let y = height * CGFloat(index) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: height))
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: width, y: y))
                }
            }
            .stroke(Color.white.opacity(0.28), lineWidth: 0.6)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Image d’aide (zébras ou peaking) alignée sur la visée, y compris en miroir avant.
struct SensorOverlay: View {
    let image: CGImage
    let angle: CGFloat
    let mirrored: Bool

    var body: some View {
        GeometryReader { geo in
            let quarter = abs(abs(angle.truncatingRemainder(dividingBy: 180)) - 90) < 1
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(
                    width: quarter ? geo.size.height : geo.size.width,
                    height: quarter ? geo.size.width : geo.size.height
                )
                .rotationEffect(.degrees(angle))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Panneau ouvert quand on touche une pastille. Le curseur reste au-dessus de l’image.
struct ControlPanel: View {
    @ObservedObject var camera: CameraController
    let panel: CameraScreen.Panel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.headline)
                Spacer()
                Button("Fermer", action: close)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.amber)
            }
            content
        }
        .padding(14)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line, lineWidth: 1))
    }

    private var title: String {
        switch panel {
        case .shutter: return "Obturation"
        case .iso: return "ISO"
        case .whiteBalance: return "Balance des blancs"
        case .audio: return "Gain micro"
        case .focus: return "Mise au point"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch panel {
        case .shutter:
            shutter
        case .iso:
            iso
        case .whiteBalance:
            whiteBalance
        case .audio:
            audio
        case .focus:
            focus
        }
    }

    /// Angle, vitesses utiles, et anti-scintillement 50 / 60 Hz.
    private var shutter: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(CameraMath.shutterSpeedLabel(angle: camera.shutterAngle, fps: camera.fps))
                .font(.title2.monospacedDigit().weight(.semibold))
                .foregroundStyle(Theme.amber)
            Slider(
                value: Binding(get: { camera.shutterAngle }, set: { camera.selectShutterAngle($0) }),
                in: 1...360
            )
            .tint(Theme.amber)
            HStack {
                preset("90°") { camera.selectShutterAngle(90) }
                preset("180°") { camera.selectShutterAngle(180) }
                preset("270°") { camera.selectShutterAngle(270) }
            }
            HStack {
                preset("50 Hz") { camera.selectShutterAngle(CameraMath.flickerFreeAngle(fps: camera.fps, mainsHz: 50)) }
                preset("60 Hz") { camera.selectShutterAngle(CameraMath.flickerFreeAngle(fps: camera.fps, mainsHz: 60)) }
            }
            Text("180° donne le flou de mouvement d’une caméra cinéma. 50 ou 60 Hz cale la vitesse sur les lumières.")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
        }
    }

    /// ISO sur une échelle logarithmique, plus les paliers habituels.
    private var iso: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(Int(camera.iso.rounded()))")
                .font(.title2.monospacedDigit().weight(.semibold))
            Slider(
                value: Binding(
                    get: { CameraMath.sliderPosition(iso: camera.iso, minISO: camera.isoMin, maxISO: camera.isoMax) },
                    set: { camera.selectISO(CameraMath.iso(at: $0, minISO: camera.isoMin, maxISO: camera.isoMax)) }
                ),
                in: 0...1
            )
            .tint(Theme.amber)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(stops, id: \.self) { stop in
                        preset("\(Int(stop))") { camera.selectISO(stop) }
                    }
                }
            }
            Text("Plage de cet objectif : \(Int(camera.isoMin)) – \(Int(camera.isoMax)).")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
        }
    }

    /// Température, teinte, presets, ou suivi automatique.
    private var whiteBalance: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Balance", selection: Binding(get: { camera.whiteBalanceMode }, set: { camera.selectWhiteBalanceMode($0) })) {
                ForEach(WhiteBalanceModeChoice.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(CameraMath.whiteBalancePresets, id: \.kelvin) { presetValue in
                        preset(presetValue.name) { camera.selectKelvin(presetValue.kelvin) }
                    }
                }
            }
            Text("\(Int(camera.kelvin)) K")
                .monospacedDigit()
            Slider(
                value: Binding(get: { camera.kelvin }, set: { camera.selectKelvin($0) }),
                in: 2500...10_000
            )
            .tint(Theme.amber)
            Text("Teinte \(Int(camera.tint))")
                .monospacedDigit()
            Slider(
                value: Binding(get: { camera.tint }, set: { camera.selectTint($0) }),
                in: -50...50
            )
            .tint(Theme.amber)
        }
    }

    /// Gain en décibels. Zéro laisse le niveau du micro tel quel.
    private var audio: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(format: "%+.0f dB", camera.audioGainDB))
                .font(.title2.monospacedDigit().weight(.semibold))
            Slider(
                value: Binding(get: { camera.audioGainDB }, set: { camera.selectAudioGain($0) }),
                in: -24...24
            )
            .tint(Theme.amber)
            preset("0 dB") { camera.selectAudioGain(0) }
            Text("Le gain est écrit dans le fichier. Le crête-mètre montre le niveau après gain.")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
        }
    }

    /// Auto continu, ou bague manuelle de  près jusqu’à loin.
    private var focus: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Point", selection: Binding(get: { camera.focusMode }, set: { camera.selectFocusMode($0) })) {
                ForEach(FocusModeChoice.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            if camera.focusMode == .manual {
                HStack {
                    Text("Près")
                    Slider(
                        value: Binding(get: { camera.lensPosition }, set: { camera.selectLensPosition($0) }),
                        in: 0...1
                    )
                    .tint(Theme.amber)
                    Text("Loin")
                }
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            } else {
                Text("Touche l’image pour faire le point à cet endroit.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
            if !camera.canManualFocus {
                Text("Cet objectif ne propose pas la mise au point manuelle.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    /// Paliers ISO qui existent vraiment sur l’objectif en cours.
    private var stops: [Float] {
        CameraMath.isoStops.filter { $0 >= camera.isoMin && $0 <= camera.isoMax }
    }

    /// Petit bouton de preset.
    private func preset(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.12), in: Capsule())
            .buttonStyle(.plain)
    }
}
