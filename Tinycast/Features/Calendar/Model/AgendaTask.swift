import Foundation

/// One Google Task, flattened out of the API so nothing JSON-shaped reaches a view.
struct AgendaTask: Identifiable, Hashable, Sendable {
    struct ID: Hashable, Sendable {
        let listID: String
        let taskID: String
    }

    let id: ID
    let title: String
    let listTitle: String
    let scheduledDay: TaskDay?
    let deadline: TaskDay?
    let webURL: URL?

    /// The day the task is shown under: the scheduled day, falling back to its deadline.
    var effectiveDay: TaskDay? { scheduledDay ?? deadline }

    func isOverdue(relativeTo today: TaskDay) -> Bool {
        if let deadline, deadline < today { return true }
        if let scheduledDay, scheduledDay < today { return true }
        return false
    }

    func overdueDay(relativeTo today: TaskDay) -> TaskDay? {
        if let deadline, deadline < today { return deadline }
        if let scheduledDay, scheduledDay < today { return scheduledDay }
        return nil
    }
}
