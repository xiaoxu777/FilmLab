//  UpdateAnnounce.swift — the launch's update check, and what the window says when it finds one.
//
//  FilmLab (round 6): SpektraLab's own notice (`UpdateCheck`, a JSON manifest and a browser link) never ran here,
//  FilmLab has its own updater instead (`Sources/Mac/Update/FilmLabUpdater.swift`): a Sparkle-format appcast, an
//  Ed25519-checked download, the swap and the reopen. This modifier, already on the root view, hosts it.

import SwiftUI

struct UpdateAnnounce: ViewModifier {
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content.modifier(FilmLabUpdateHost())
        #else
        content
        #endif
    }
}
