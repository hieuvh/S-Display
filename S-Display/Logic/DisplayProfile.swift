import Foundation

struct DisplayProfile: Codable, Identifiable {
    struct Target: Codable {
        let uuid: String
        let name: String
        let mode: RawMode?
    }

    let id: UUID
    let name: String
    let enabled: [Target]
    let disabled: [String]

    /// An unplugged target must stop the transition before any further display is disabled.
    @MainActor
    func apply(
        online: () async -> Set<String>,
        enable: (Target) async -> Void,
        configure: (Target) async -> Bool,
        disable: (String, Set<String>) async -> Bool
    ) async throws {
        guard !enabled.isEmpty else { throw ProfileError.empty }
        let required = Set(enabled.map(\.uuid))
        for target in enabled {
            let connected = await online()
            try Task.checkCancellation()
            if !connected.contains(target.uuid) {
                await enable(target)
                guard (await online()).contains(target.uuid) else { throw ProfileError.missing(target.name) }
            }
        }
        for target in enabled {
            try Task.checkCancellation()
            guard await configure(target) else { throw ProfileError.mode(target.name) }
        }
        for uuid in disabled where !required.contains(uuid) {
            let connected = await online()
            if let missing = enabled.first(where: { !connected.contains($0.uuid) }) {
                throw ProfileError.missing(missing.name)
            }
            try Task.checkCancellation()
            if connected.contains(uuid), !(await disable(uuid, required)) {
                throw ProfileError.disconnect
            }
        }
    }
}

enum ProfileError: LocalizedError {
    case empty, missing(String), mode(String), disconnect

    var errorDescription: String? {
        switch self {
        case .empty: "A profile needs at least one visible display."
        case .missing(let name): "Connect \(name) and try again. The profile stopped."
        case .mode(let name): "The saved resolution for \(name) could not be applied. The profile stopped."
        case .disconnect: "The display setup changed or a display could not be turned off. Check the connections and retry."
        }
    }
}
