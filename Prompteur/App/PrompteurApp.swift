import SwiftUI

/// Prompteur seul. Aucune caméra, aucun micro : une autre app peut filmer sans être coupée.
@main
struct PrompteurApp: App {
    var body: some Scene {
        WindowGroup {
            PrompterScreen()
        }
    }
}
