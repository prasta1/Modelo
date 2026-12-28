import Foundation

/// A titled bucket of conversations for the sidebar list.
struct ConversationBucket: Identifiable {
    let id: String
    let title: String
    let conversations: [Conversation]
}

/// Chats started in a project, split out of the main list (#72).
struct ProjectChats {
    /// Keyed by the project's normalized path (`ConversationGrouping.normalizedPath`).
    let byProject: [String: [Conversation]]
    /// Everything else, in the original order: the main Conversations list.
    let rest: [Conversation]
}

/// Pure date-bucketing of conversations for the sidebar. Kept out of the view so
/// the bucketing reads clearly and can be unit-tested. Folder and pinned grouping
/// live in the view since they depend on SwiftData relationships.
enum ConversationGrouping {
    private enum DateBucket: String, CaseIterable {
        case today, thisWeek, thisMonth, older

        var title: String {
            switch self {
            case .today:     "Today"
            case .thisWeek:  "This Week"
            case .thisMonth: "This Month"
            case .older:     "Older"
            }
        }
    }

    /// Standardized so "/a/b/" and "/a/b" (or a path with "..") name the same project.
    static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Moves chats scoped to one of `projectPaths` under that project. A chat stays in
    /// the main list when it's pinned or filed in a folder (the user put it there,
    /// Archive included), or when its project isn't in the sidebar any more, so
    /// removing a project never hides its chats. Matched by path: a moved directory
    /// re-added as a project won't pick up its old chats.
    static func projectChats(_ conversations: [Conversation], projectPaths: [String]) -> ProjectChats {
        let paths = Set(projectPaths.map(normalizedPath))
        var byProject: [String: [Conversation]] = [:]
        var rest: [Conversation] = []
        for convo in conversations {
            if !convo.isPinned, convo.folder == nil,
               let raw = convo.projectPath, !raw.isEmpty,
               case let path = normalizedPath(raw), paths.contains(path) {
                byProject[path, default: []].append(convo)
            } else {
                rest.append(convo)
            }
        }
        return ProjectChats(byProject: byProject, rest: rest)
    }

    /// Groups `conversations` (already sorted newest-first) into date buckets.
    /// `now` is injected so the bucketing is testable.
    static func dateBuckets(_ conversations: [Conversation], now: Date) -> [ConversationBucket] {
        let cal = Calendar.current

        var byBucket: [DateBucket: [Conversation]] = [:]
        for convo in conversations {
            let d = convo.createdAt
            let bucket: DateBucket
            if cal.isDate(d, inSameDayAs: now) {
                bucket = .today
            } else if cal.isDate(d, equalTo: now, toGranularity: .weekOfYear) {
                bucket = .thisWeek
            } else if cal.isDate(d, equalTo: now, toGranularity: .month) {
                bucket = .thisMonth
            } else {
                bucket = .older
            }
            byBucket[bucket, default: []].append(convo)
        }

        return DateBucket.allCases.compactMap { b in
            guard let convos = byBucket[b], !convos.isEmpty else { return nil }
            return ConversationBucket(id: "date:" + b.rawValue, title: b.title, conversations: convos)
        }
    }
}
