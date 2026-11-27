import Foundation
import Testing

@MainActor
struct DisplayProfileTests {
    let profile = DisplayProfile(id: UUID(), name: "Desk",
                                 enabled: [.init(uuid: "desk", name: "Desk monitor", mode: nil)],
                                 disabled: ["laptop", "unplugged"])

    @Test func savedProfileEnablesAndConfiguresBeforeDisabling() async throws {
        let saved = try JSONDecoder().decode(DisplayProfile.self, from: JSONEncoder().encode(profile))
        var online: Set<String> = ["laptop", "extra"]
        var actions: [String] = []
        try await saved.apply {
            online
        } enable: { target in
            actions.append("on")
            online.insert(target.uuid)
        } configure: { _ in
            actions.append("size")
            return true
        } disable: { uuid, required in
            #expect(required == ["desk"])
            actions.append("off")
            online.remove(uuid)
            return true
        }
        #expect(actions == ["on", "size", "off"])
        #expect(online == ["desk", "extra"])
    }

    @Test func absentTargetPreservesVisibleDisplay() async {
        var disabled = false
        await #expect(throws: ProfileError.self) {
            try await profile.apply { ["laptop"] } enable: { _ in } configure: { _ in true } disable: { _, _ in
                disabled = true
                return true
            }
        }
        #expect(!disabled)
    }

    @Test func unplugDuringModeChangeStopsBeforeBlackout() async {
        var online: Set<String> = ["desk", "laptop"]
        var disabled = false
        await #expect(throws: ProfileError.self) {
            try await profile.apply { online } enable: { _ in } configure: { _ in
                online.remove("desk")
                return true
            } disable: { _, _ in
                disabled = true
                return true
            }
        }
        #expect(!disabled)
    }

    @Test func cancellingDuringConfigurationPreventsBlackout() async {
        var disabled = false
        let task = Task {
            try await profile.apply { ["desk", "laptop"] } enable: { _ in } configure: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            } disable: { _, _ in
                disabled = true
                return true
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!disabled)
    }
}
