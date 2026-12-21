import Foundation

/// Decodes Google Tasks API v1 pages, skipping anything the agenda could not show.
enum GoogleTasksFeed {
    struct TaskListsPage: Equatable, Sendable {
        let lists: [GoogleTaskList]
        let nextPageToken: String?
    }

    struct TasksPage: Equatable, Sendable {
        let tasks: [AgendaTask]
        let nextPageToken: String?
    }

    static func decodeTaskLists(from data: Data) throws -> TaskListsPage {
        let page = try JSONDecoder().decode(ListsPayload.self, from: data)
        let lists = (page.items ?? []).compactMap { item -> GoogleTaskList? in
            let id = trimmed(item.id)
            guard !id.isEmpty else { return nil }
            let title = trimmed(item.title)
            return GoogleTaskList(id: id, title: title.isEmpty ? "Untitled List" : title)
        }
        return TaskListsPage(lists: lists, nextPageToken: token(page.nextPageToken))
    }

    static func decodeTasks(
        from data: Data, listID: String, listTitle: String
    ) throws -> TasksPage {
        let page = try JSONDecoder().decode(TasksPayload.self, from: data)
        let tasks = (page.items ?? []).compactMap { item -> AgendaTask? in
            let taskID = trimmed(item.id)
            guard !taskID.isEmpty, item.status != "completed", item.deleted != true,
                item.hidden != true
            else { return nil }
            let title = trimmed(item.title)
            return AgendaTask(
                id: AgendaTask.ID(listID: listID, taskID: taskID),
                title: title.isEmpty ? "(No Title)" : title,
                listTitle: listTitle,
                scheduledDay: item.due?.day,
                deadline: item.deadline?.day,
                webURL: webURL(from: item.webViewLink))
        }
        return TasksPage(tasks: tasks, nextPageToken: token(page.nextPageToken))
    }

    // MARK: - Payloads

    private struct ListsPayload: Decodable {
        let items: [ListItem]?
        let nextPageToken: String?
    }

    private struct ListItem: Decodable {
        let id: String?
        let title: String?
    }

    private struct TasksPayload: Decodable {
        let items: [TaskItem]?
        let nextPageToken: String?
    }

    private struct TaskItem: Decodable {
        let id: String?
        let title: String?
        let status: String?
        let deleted: Bool?
        let hidden: Bool?
        let due: DayValue?
        let deadline: DayValue?
        let webViewLink: String?
    }

    /// `due` is a string and `deadline` an object or string; every form is best-effort.
    private struct DayValue: Decodable {
        let day: TaskDay?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                day = TaskDay(rfc3339DatePrefix: text)
                return
            }
            day = (try? container.decode(DayObject.self)).flatMap(\.day)
        }

        private struct DayObject: Decodable {
            let date: String?

            var day: TaskDay? { date.flatMap(TaskDay.init(rfc3339DatePrefix:)) }
        }
    }

    // MARK: - Fields

    private static func trimmed(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func token(_ value: String?) -> String? {
        let text = trimmed(value)
        return text.isEmpty ? nil : text
    }

    private static func webURL(from value: String?) -> URL? {
        let text = trimmed(value)
        guard !text.isEmpty, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }
}
