import SwiftUI

/// Hauteur de chaque phrase, pour sauter de l’une à l’autre.
struct SentenceHeightsKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// Texte défilant au-dessus de la visée. Il n’est pas dans le fichier enregistré.
struct TeleprompterOverlay: View {
    @ObservedObject var model: TeleprompterModel

    var body: some View {
        GeometryReader { geo in
            let guide = geo.size.height * 0.1
            let sentences = model.script.isEmpty
                ? ["Ouvre Textes pour coller ton script."]
                : ScriptSentences.split(model.script)
            let spacing = model.fontSize * 0.35
            ZStack(alignment: .top) {
                VStack(spacing: spacing) {
                    ForEach(Array(sentences.enumerated()), id: \.offset) { index, sentence in
                        Text(sentence)
                            .font(.system(size: model.fontSize, weight: .bold))
                            .lineSpacing(model.fontSize * 0.22)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.95), radius: 2, y: 1)
                            .shadow(color: .black.opacity(0.8), radius: 10, y: 2)
                            .frame(maxWidth: .infinity)
                            .background(sentenceReader(index))
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, guide)
                .offset(y: -model.offset)
                .scaleEffect(x: model.mirrored ? -1 : 1, y: 1)
                .onPreferenceChange(SentenceHeightsKey.self) { heights in
                    model.updateSentenceLayout(heights, expected: sentences.count, spacing: spacing)
                }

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
    }

    /// Mesure une phrase, sans le décalage qui fait défiler l’ensemble.
    private func sentenceReader(_ index: Int) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: SentenceHeightsKey.self, value: [index: proxy.size.height])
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
