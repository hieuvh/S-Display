import CoreGraphics
import Foundation
import Observation
import os

/// The online displays, kept current from WindowServer's reconfiguration callback.
/// It is also how operations confirm their effect: they wait for the display set to change
/// instead of trusting `CGCompleteDisplayConfiguration`'s result or polling.
@MainActor
@Observable
final class DisplayRegistry {
    private(set) var displays: [DisplayInfo] = []
    private(set) var hasLoaded = false
    private(set) var hasFullModes = false

    /// Called after every refresh, on the main actor.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshToken: UInt64 = 0
    @ObservationIgnored private var appliedToken: UInt64 = 0
    @ObservationIgnored private var fullModeClients = 0
    @ObservationIgnored private var waiters: [UUID: Waiter] = [:]

    private struct Waiter {
        let condition: ([DisplayInfo]) -> Bool
        let continuation: CheckedContinuation<Bool, Never>
        let timeoutTask: Task<Void, Never>
    }

    func start() {
        activeRegistry = self
        CGDisplayRegisterReconfigurationCallback(displayReconfigured, nil)
        refresh()
    }

    /// Retains full mode enumeration while UI or a HiDPI reload needs `DisplayInfo.stops`.
    /// When no client holds it (idle in menu bar), snapshots skip `CGDisplayCopyAllDisplayModes`,
    /// avoiding SkyLight's ~5 MB in-process mode list cache until the popover is actually opened.
    func beginFullModes() {
        fullModeClients += 1
        // An idle snapshot may still be in flight even if the last applied snapshot was full.
        if fullModeClients == 1 {
            refresh()
        }
    }

    func endFullModes() {
        fullModeClients = max(0, fullModeClients - 1)
    }

    func display(uuid: String) -> DisplayInfo? {
        displays.first { $0.uuid == uuid }
    }

    /// Triggers an off-main-thread display snapshot; stale snapshots never overwrite newer ones.
    func refresh() {
        Task { await refreshNow() }
    }

    /// Reads the online displays off the main thread and updates `displays` once complete.
    func refreshNow(includeModes: Bool? = nil) async {
        let shouldIncludeModes = includeModes ?? (fullModeClients > 0)
        refreshToken &+= 1
        let token = refreshToken
        let snapshot = await Task.detached(priority: .userInitiated) {
            DisplayEnumerator.onlineDisplays(includeModes: shouldIncludeModes)
        }.value
        guard token > appliedToken else { return }
        appliedToken = token
        applySnapshot(snapshot, hasModes: shouldIncludeModes)
    }

    /// Reconfiguration events come in bursts (one per display and flag); coalesce them.
    func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.refreshNow()
        }
    }

    /// Returns true as soon as `condition` holds for the display list, re-checked on every refresh,
    /// or false once `timeout` passes (after one last fresh look).
    func waitUntil(timeout: Duration, _ condition: @escaping ([DisplayInfo]) -> Bool) async -> Bool {
        if condition(displays) { return true }
        let key = UUID()
        return await withCheckedContinuation { continuation in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, let self, self.waiters[key] != nil else { return }
                let shouldIncludeModes = self.fullModeClients > 0
                self.refreshToken &+= 1
                let token = self.refreshToken
                let snapshot = await Task.detached(priority: .userInitiated) {
                    DisplayEnumerator.onlineDisplays(includeModes: shouldIncludeModes)
                }.value
                guard let waiter = self.waiters.removeValue(forKey: key) else { return }
                if token > self.appliedToken {
                    self.appliedToken = token
                    self.applySnapshot(snapshot, hasModes: shouldIncludeModes)
                }
                waiter.continuation.resume(returning: waiter.condition(self.displays))
            }
            waiters[key] = Waiter(condition: condition, continuation: continuation, timeoutTask: timeoutTask)
        }
    }

    private func applySnapshot(_ snapshot: [DisplayInfo], hasModes: Bool) {
        if !hasLoaded { hasLoaded = true }
        if hasFullModes != hasModes { hasFullModes = hasModes }
        if displays != snapshot { displays = snapshot }
        for (key, waiter) in waiters where waiter.condition(displays) {
            waiters[key] = nil
            waiter.timeoutTask.cancel()
            waiter.continuation.resume(returning: true)
        }
        onChange?()
    }
}

@MainActor private weak var activeRegistry: DisplayRegistry?

private func displayReconfigured(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ userInfo: UnsafeMutableRawPointer?) {
    // Every change arrives twice: once before (beginConfiguration) and once after it lands.
    guard !flags.contains(.beginConfigurationFlag) else { return }
    Log.displays.debug("reconfigured display \(display) flags 0x\(String(flags.rawValue, radix: 16))")
    Task { @MainActor in activeRegistry?.scheduleRefresh() }
}

enum Log {
    static let displays = Logger(subsystem: "com.huyly.sdisplay", category: "displays")
    static let blackOut = Logger(subsystem: "com.huyly.sdisplay", category: "blackout")
    static let scaling = Logger(subsystem: "com.huyly.sdisplay", category: "scaling")
}
