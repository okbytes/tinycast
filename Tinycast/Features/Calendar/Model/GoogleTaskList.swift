import Foundation

/// One Google Tasks list, flattened out of the API so nothing JSON-shaped reaches a view.
struct GoogleTaskList: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
}
