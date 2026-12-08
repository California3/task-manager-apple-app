import Foundation

struct DemoWorkspace {
    private var tasks: [WorkItem] = [
        WorkItem(id: .init(kind: .tasks, value: "report"), title: "Build weekly report",
                 status: "running", updated: .now.addingTimeInterval(-120),
                 message: "Summarizing this week’s work.", progress: 68, category: "Report"),
        WorkItem(id: .init(kind: .tasks, value: "sync"), title: "Sync project files",
                 status: "success", updated: .now.addingTimeInterval(-1_800),
                 message: "24 files synchronized.", progress: 100, category: "Workspace")
    ]

    private var todos: [WorkItem] = [
        WorkItem(id: .init(kind: .todos, value: "notes"), title: "Review release notes",
                 status: "waiting_user", updated: .now.addingTimeInterval(-480),
                 message: "The draft is ready for review.",
                 brief: "Check the draft against the shipped changes.",
                 plan: "1. Read the draft.\n2. Check the changes.\n3. Approve the notes.", priority: 1),
        WorkItem(id: .init(kind: .todos, value: "checklist"), title: "Write onboarding checklist",
                 status: "pending", updated: .now.addingTimeInterval(-2_400),
                 brief: "List the first steps for a new team member.", priority: 0)
    ]

    func items(_ kind: WorkItem.Kind, search: String) -> [WorkItem] {
        let source = kind == .tasks ? tasks : todos
        guard !search.isEmpty else { return source }
        return source.filter {
            [$0.title, $0.message, $0.brief].compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    func logs(for id: WorkItem.ID) -> [TaskLog] {
        switch id.value {
        case "report":
            return [
                TaskLog(id: 1, ts: .now.addingTimeInterval(-240), level: "info", content: "Collected activity from three projects."),
                TaskLog(id: 2, ts: .now.addingTimeInterval(-120), level: "info", content: "Generating the summary.")
            ]
        case "sync":
            return [TaskLog(id: 1, ts: .now.addingTimeInterval(-1_800), level: "info", content: "All files synchronized.")]
        default:
            return []
        }
    }

    mutating func create(_ draft: TodoDraft) -> WorkItem {
        let item = WorkItem(id: .init(kind: .todos, value: UUID().uuidString),
                            title: draft.title, status: "pending", updated: .now,
                            brief: draft.body, priority: draft.priority)
        todos.insert(item, at: 0)
        return item
    }

    mutating func markDone(_ id: WorkItem.ID) -> WorkItem {
        let index = todos.firstIndex { $0.id == id }!
        let previous = todos[index]
        let completed = WorkItem(id: id, title: previous.title, status: "done", updated: .now,
                                 message: previous.message, brief: previous.brief,
                                 plan: previous.plan, priority: previous.priority)
        todos[index] = completed
        return completed
    }
}
