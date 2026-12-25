import SwiftUI

// Each conversation in the drawer shows the icon of the app it worked in (the owner's examples: Notes,
// Starbucks, WeChat), found by AppIconStore.

extension SavedSession {
    /// The app the conversation worked in: its newest task's app (`TaskApps`, kept on the task's card),
    /// or for an outside agent's own steps, the app most of them ran in. Nil before any step in an app.
    @MainActor var app: String? {
        if let task = entries.last(where: { entry in
            guard case .plan(let steps) = entry.kind, entry.interrupted != true else { return false }
            // Older saved cards can carry an app without completion metadata.
            return TaskApps.key(entry.app) != nil || (entry.ended != nil && !steps.isEmpty)
        }) {
            return TaskApps.key(task.app)
        }
        return TaskApps.mostStepped(entries.map { if case .step = $0.kind { $0.app } else { nil } })
    }
}
