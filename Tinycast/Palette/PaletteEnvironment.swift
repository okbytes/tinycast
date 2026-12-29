import SwiftUI

extension View {
    /// Shared, so the ⌘K menu's own hosted hierarchy cannot drift from the palette's.
    func paletteEnvironment(_ core: AppCore) -> some View {
        self
            .environment(core)
            .environment(core.settings)
            .environment(core.palette)
            .environment(core.appIndex)
            .environment(core.clipboardStore)
            .environment(core.visibility)
            .environment(core.aliases)
            .environment(core.currencyRates)
            .environment(core.runningApps)
            .environment(core.hotKeys)
            .environment(core.uninstall)
    }
}
