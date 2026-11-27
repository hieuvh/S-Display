import Foundation
import Observation

@MainActor
@Observable
final class ProfileService {
    private(set) var profiles: [DisplayProfile]
    private(set) var applying: String?
    private(set) var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    private let registry: DisplayRegistry
    private let blackOut: BlackOutService
    private let resolution: ResolutionService
    private let storageKey = "displayProfiles"

    init(registry: DisplayRegistry, blackOut: BlackOutService, resolution: ResolutionService) {
        self.registry = registry
        self.blackOut = blackOut
        self.resolution = resolution
        profiles = UserDefaults.standard.data(forKey: storageKey).flatMap {
            try? JSONDecoder().decode([DisplayProfile].self, from: $0)
        } ?? []
    }

    func save(name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard applying == nil else { return }
        guard !name.isEmpty else {
            error = "Enter a name to save this profile."
            return
        }
        guard !profiles.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            error = "A profile named \(name) already exists. Choose another name."
            return
        }
        let visible = registry.displays.filter(\.isViewable)
        guard !visible.isEmpty else {
            error = ProfileError.empty.localizedDescription
            return
        }
        let enabled = visible.map {
            DisplayProfile.Target(uuid: $0.uuid, name: $0.name, mode: $0.isMirrorTarget ? nil : $0.current)
        }
        let on = Set(enabled.map(\.uuid))
        let off = blackOut.offRecords.map(\.uuid).filter { !on.contains($0) }
        persist(profiles + [DisplayProfile(id: UUID(), name: name, enabled: enabled, disabled: off)])
    }

    func remove(_ id: UUID) {
        persist(profiles.filter { $0.id != id })
    }

    private func persist(_ updated: [DisplayProfile]) {
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(updated), forKey: storageKey)
            profiles = updated
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func cancelAndWait() async {
        task?.cancel()
        await task?.value
    }

    func apply(_ profile: DisplayProfile) {
        guard task == nil else { return }
        applying = profile.name
        error = nil
        task = Task {
            defer {
                applying = nil
                task = nil
            }
            do {
                try await profile.apply {
                    await self.registry.refreshNow()
                    return Set(self.registry.displays.filter(\.isViewable).map(\.uuid))
                } enable: { target in
                    if let record = self.blackOut.offRecords.first(where: { $0.uuid == target.uuid }) {
                        await self.blackOut.turnOn(record)
                    }
                } configure: { target in
                    guard let display = self.registry.display(uuid: target.uuid) else { return false }
                    guard let mode = target.mode, display.current?.hasSameShape(as: mode) != true else { return true }
                    return await self.resolution.apply(mode, to: display)
                } disable: { uuid, required in
                    guard let display = self.registry.display(uuid: uuid) else { return true }
                    await self.blackOut.turnOff(display, requiring: required)
                    return self.registry.display(uuid: uuid) == nil && self.blackOut.errors[uuid] == nil
                }
            } catch is CancellationError {
                // The user chose Turn All On.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
