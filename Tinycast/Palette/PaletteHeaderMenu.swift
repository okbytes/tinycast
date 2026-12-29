import Foundation

/// The filter a screen hangs off the header: what its button says, and the rows it opens.
@MainActor struct PaletteHeaderMenu {
    let title: String
    let systemImage: String
    let help: String
    /// Stated by each screen, so resizing one menu never moves another.
    let width: CGFloat
    /// The menu opens on the value in force, like a pop-up button's.
    let activeRow: Int
    let content: () -> PopoverMenuContent

    /// The first option is the one that filters nothing, so a divider follows it.
    init<Option: Equatable>(
        _ options: [Option], current: Option, title: KeyPath<Option, String>,
        systemImage: KeyPath<Option, String>, help: String, width: CGFloat,
        select: @escaping (Option) -> Void
    ) {
        self.title = current[keyPath: title]
        self.systemImage = current[keyPath: systemImage]
        self.help = help
        self.width = width
        activeRow = options.firstIndex(of: current) ?? 0
        content = {
            PopoverMenuContent(
                items: options.enumerated().map { index, option in
                    var item = PopoverMenuItem(
                        title: option[keyPath: title], systemImage: option[keyPath: systemImage],
                        startsSection: index == 1
                    ) { select(option) }
                    item.isCurrent = option == current
                    return item
                })
        }
    }
}
