import Foundation

/// The last list the phone sent, kept where both the app and the complication can read it.
struct SavedTasks: Codable, Equatable {
    var snapshot: WatchSnapshot
    /// Made-up data from `-demo`. The real app ignores it.
    var isDemo = false

    static let group = "group.com.emmajsadams.navi"
    static var file: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appending(path: "tasks.json") }

    static func load(from file: URL? = file) -> SavedTasks? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SavedTasks.self, from: $0) }
    }
    func save(to file: URL? = file) {
        guard var file, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }
}
