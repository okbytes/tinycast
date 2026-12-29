import SwiftUI

struct EmptyResults: View {
    @Environment(PaletteState.self) private var palette
    let text: String

    var body: some View {
        ContentUnavailableView(text, systemImage: palette.mode.systemImage)
            .controlSize(.small)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
