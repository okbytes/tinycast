import SwiftUI

extension View {
    /// The same fade at every offset keeps moving rows clear of the field and actions.
    func paletteScrollEdges() -> some View {
        let fade = Theme.Size.edgeFade
        return mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
                    .padding(.top, Theme.Size.headerHeight + Theme.Size.headerPadding - fade / 2)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
                    .padding(.bottom, Theme.Size.bottomBarHeight - fade / 2)
            }
            .ignoresSafeArea()
        }
    }
}
