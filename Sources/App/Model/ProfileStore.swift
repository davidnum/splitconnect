import Foundation
import Observation

@MainActor
@Observable
final class ProfileStore {
    private(set) var profiles: [VPNProfile] = []
    var lastError: String?

    private let fileURL: URL

    init(directory: URL = ProfileStore.defaultDirectory) {
        fileURL = directory.appendingPathComponent("profiles.json")
        load()
    }

    nonisolated static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SplitConnect", isDirectory: true)
    }

    func profile(id: UUID?) -> VPNProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    func profile(named name: String) -> VPNProfile? {
        profiles.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func isNameTaken(_ name: String, excluding id: UUID? = nil) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return profiles.contains { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    func upsert(_ profile: VPNProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        persist()
    }

    func update(_ id: UUID, _ change: (inout VPNProfile) -> Void) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        change(&profiles[index])
        persist()
    }

    func remove(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        KeychainStore.deleteAll(profileID: id)
        persist()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        profiles.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    func duplicate(_ id: UUID) -> VPNProfile? {
        guard let original = profile(id: id) else { return nil }
        var copy = original
        copy.id = UUID()
        var name = String(localized: "\(original.name) — copy")
        var counter = 2
        while isNameTaken(name) {
            name = String(localized: "\(original.name) — copy \(counter)")
            counter += 1
        }
        copy.name = name
        for kind in SecretKind.allCases {
            if let value = try? KeychainStore.read(kind, profileID: original.id) {
                try? KeychainStore.save(value, kind: kind, profileID: copy.id, profileName: copy.name)
            }
        }
        upsert(copy)
        return copy
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        do {
            profiles = try JSONDecoder().decode([VPNProfile].self, from: data).map { profile in
                var migrated = profile
                migrated.adoptBuiltInRouteGroups()
                return migrated
            }
        } catch {
            lastError = String(localized: "Could not read profiles: \(error.localizedDescription)")
        }
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(profiles)
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            lastError = String(localized: "Could not save profiles: \(error.localizedDescription)")
        }
    }
}
