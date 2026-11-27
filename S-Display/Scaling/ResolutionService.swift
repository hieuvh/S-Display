import CoreGraphics
import Observation

/// Applies display modes and verifies the resulting geometry and refresh rate with WindowServer.
@MainActor
@Observable
final class ResolutionService {
    private(set) var busy: Set<String> = []
    private(set) var errors: [String: String] = [:]

    @ObservationIgnored private let registry: DisplayRegistry

    init(registry: DisplayRegistry) {
        self.registry = registry
    }

    func apply(_ stop: ModeStop, to display: DisplayInfo) async {
        await apply(stop.mode, to: display)
    }

    /// Keep the trial scoped to the app until explicitly accepted.
    func preview(_ mode: RawMode, on display: DisplayInfo) async {
        let uuid = display.uuid
        guard !busy.contains(uuid), !display.isMirrorTarget, let previous = display.current else { return }
        busy.insert(uuid)
        errors[uuid] = nil
        defer { busy.remove(uuid) }
        await ResolutionTrial.run(previous: previous, requested: mode) {
            self.registry.display(uuid: uuid)?.current
        } apply: { requested, phase in
            guard let live = self.registry.display(uuid: uuid), !live.isMirrorTarget else { return false }
            return await self.switchMode(requested, display: live,
                                         option: phase == .preview ? .forAppOnly : .permanently,
                                         requireSuccessfulCommit: phase == .keep)
        } confirm: {
            await ResolutionConfirmation().ask(display: display.name, mode: mode)
        }
    }

    @discardableResult
    func apply(_ mode: RawMode, to display: DisplayInfo) async -> Bool {
        let uuid = display.uuid
        guard !busy.contains(uuid) else { return false }
        errors[uuid] = nil
        // A mirror's mode is driven by its source; setting it on the target hangs or fails.
        guard !display.isMirrorTarget else {
            errors[uuid] = "\(display.name) is mirroring another display; change the size there."
            return false
        }
        busy.insert(uuid)
        defer { busy.remove(uuid) }

        return await switchMode(mode, display: display, option: .permanently)
    }

    private func switchMode(_ mode: RawMode, display: DisplayInfo, option: CGConfigureOption,
                            requireSuccessfulCommit: Bool = false) async -> Bool {
        let uuid = display.uuid
        let label = "\(mode.width)×\(mode.height)\(mode.isHiDPI ? " HiDPI" : "")"
        Log.scaling.info("\(display.name, privacy: .public): switching to \(label, privacy: .public) @\(mode.refreshRate) Hz")
        let result = await DisplayConfigurator.shared.apply(mode, to: display.id, option: option, uuid: uuid)
        await registry.refreshNow()
        let applied = await registry.waitUntil(timeout: .seconds(5)) { displays in
            guard let current = displays.first(where: { $0.uuid == uuid })?.current else { return false }
            return current.hasSameShape(as: mode)
        }
        let confirmed = applied && (!requireSuccessfulCommit || result == .success)
        if !confirmed {
            errors[uuid] = SDisplayError.modeNotApplied(label, result).localizedDescription
        }
        return confirmed
    }
}
