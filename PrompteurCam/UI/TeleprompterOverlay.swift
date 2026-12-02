import SwiftUI

/// Hauteur du bloc de texte, pour savoir quand la dernière ligne atteint le repère.
struct TextHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 1
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Texte défilant au-dessus de la visée. Il n’est pas dans le fichier enregistré.
struct TeleprompterOverlay: View {
    @ObservedObject var model: TeleprompterModel

    var body: some View {
        GeometryReader { geo in
            let guide = geo.size.height * 0.1
            ZStack(alignment: .top) {
                Text(model.script.isEmpty ? "Ouvre Textes pour coller ton script." : model.script)
                    .font(.system(size: model.fontSize, weight: .bold))
                    .lineSpacing(model.fontSize * 0.22)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.95), radius: 2, y: 1)
                    .shadow(color: .black.opacity(0.8), radius: 10, y: 2)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity)
                    .background(heightReader)
                    .padding(.top, guide)
                    .offset(y: -model.offset)
                    .scaleEffect(x: model.mirrored ? -1 : 1, y: 1)

                Capsule()
                    .fill(Theme.amber)
                    .frame(height: 3)
                    .padding(.horizontal, 36)
                    .offset(y: guide)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .background(alignment: .top) {
            LinearGradient(
                colors: [Color.black.opacity(model.scrim), .clear],
                startPoint: .top,
                endPoint: .center
            )
            .allowsHitTesting(false)
        }
        .mask(fade)
        .allowsHitTesting(false)
        .accessibilityLabel("Prompteur")
        .onPreferenceChange(TextHeightKey.self) { height in
            guard abs(height - model.textHeight) > 0.5 else { return }
            model.textHeight = height
        }
    }

    /// Mesure le texte seul, sans le décalage qui le fait défiler.
    private var heightReader: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: TextHeightKey.self, value: proxy.size.height)
        }
    }

    /// Estompe le bas du texte pour qu’il passe sous les réglages sans gêner la lecture.
    private var fade: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.58),
                .init(color: .clear, location: 0.84)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}
