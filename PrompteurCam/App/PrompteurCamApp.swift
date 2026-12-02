import SwiftUI

/// Point d’entrée. Un seul écran, pas de compte, pas de réseau.
@main
struct PrompteurCamApp: App {
    var body: some Scene {
        WindowGroup {
            CameraScreen()
        }
    }
}
