import Foundation

struct TerminalWorkspaceStore {
    struct Snapshot: Codable {
        struct SidebarItem: Codable {
            struct Session: Codable {
                let id: UUID
                let workingDirectoryPath: String
            }

            enum Kind: String, Codable {
                case tab
                case divider
            }

            let kind: Kind
            let workingDirectoryPath: String?
            let isActive: Bool
            var root: TerminalSplitNode? = nil
            var focusedTerminalID: UUID? = nil
            var sessions: [Session]? = nil

            static let divider = Self(
                kind: .divider,
                workingDirectoryPath: nil,
                isActive: false
            )

            static func tab(
                workingDirectoryPath: String,
                isActive: Bool,
                root: TerminalSplitNode? = nil,
                focusedTerminalID: UUID? = nil,
                sessions: [Session]? = nil
            ) -> Self {
                Self(
                    kind: .tab,
                    workingDirectoryPath: workingDirectoryPath,
                    isActive: isActive,
                    root: root,
                    focusedTerminalID: focusedTerminalID,
                    sessions: sessions
                )
            }
        }

        let items: [SidebarItem]
        var isSidebarVisible: Bool? = nil
    }

    private let defaults: any PreferencesStoring

    init(defaults: any PreferencesStoring) {
        self.defaults = defaults
    }

    func load() -> Snapshot? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    func save(_ snapshot: Snapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Self.key)
    }

    private static let key = "terminal.workspace"
}
