import Foundation
import Observation

@MainActor
@Observable
final class RouteGroupStore {
    private(set) var customGroups: [RouteGroup] = []
    var lastError: String?

    private let fileURL: URL

    init(directory: URL = ProfileStore.defaultDirectory) {
        fileURL = directory.appendingPathComponent("route-groups.json")
        load()
    }

    var allGroups: [RouteGroup] { RouteGroup.builtIn + customGroups }

    func group(id: String) -> RouteGroup? {
        allGroups.first { $0.id == id }
    }

    func isNameTaken(_ name: String, excluding id: String?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return allGroups.contains { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    func upsert(_ group: RouteGroup) {
        guard !group.isBuiltIn else { return }
        if let index = customGroups.firstIndex(where: { $0.id == group.id }) {
            customGroups[index] = group
        } else {
            customGroups.append(group)
        }
        persist()
    }

    func remove(_ id: String) {
        customGroups.removeAll { $0.id == id }
        persist()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            customGroups = try JSONDecoder().decode([RouteGroup].self, from: data).filter { !$0.isBuiltIn }
        } catch {
            lastError = String(localized: "Could not read network groups: \(error.localizedDescription)")
        }
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(customGroups).write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            lastError = String(localized: "Could not save network groups: \(error.localizedDescription)")
        }
    }
}
