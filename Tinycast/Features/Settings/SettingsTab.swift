enum SettingsTab: CaseIterable, Identifiable {
    case general, applications, systemActions, commands,
        clipboard, windowManagement,
        permissions, backup
    /// The case, never an index: a selectable `List` flattens section and row IDs together.
    var id: Self { self }

    var title: String {
        switch self {
        case .general: return "General"
        case .applications: return "Applications"
        case .systemActions: return "System Actions"
        case .commands: return "Commands"
        case .windowManagement: return "Window Management"
        case .clipboard: return "Clipboard"
        case .permissions: return "Permissions"
        case .backup: return "Backup"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape.fill"
        case .applications: return "square.grid.2x2.fill"
        case .systemActions: return "bolt.fill"
        case .commands: return "terminal.fill"
        case .windowManagement: return "macwindow"
        case .clipboard: return "doc.on.clipboard.fill"
        case .permissions: return "hand.raised.fill"
        case .backup: return "arrow.counterclockwise"
        }
    }
}

/// Untitled groups in display order; not `.Section`, which would shadow SwiftUI's `Section`.
enum SettingsSection: CaseIterable, Identifiable {
    case general, launcher, features, advanced
    /// See `SettingsTab.id`: distinct types keep the two namespaces from colliding.
    var id: Self { self }

    var tabs: [SettingsTab] {
        switch self {
        case .general: return [.general, .permissions]
        case .launcher:
            return [.applications, .systemActions, .commands]
        case .features:
            return [.clipboard, .windowManagement]
        case .advanced: return [.backup]
        }
    }
}
