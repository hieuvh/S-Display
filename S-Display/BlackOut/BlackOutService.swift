import AppKit
import CoreGraphics
import Observation

/// Turns physical displays fully off and on with SkyLight's `SLSConfigureDisplayEnabled`, the way
/// Lunar's BlackOut and BetterDisplay's Disconnect work: the display leaves the layout, windows move to the
/// remaining displays, and the panel gets no signal. Changes use `.permanently`, so a display stays off
/// after S-Display quits; replugging its cable or restarting the Mac brings it back.
@MainActor
@Observable
final class BlackOutService {
    private(set) var offRecords: [OffDisplayRecord] = Preferences.offRecords
    /// UUIDs of displays with an operation in flight; reconcile leaves them alone.
    private(set) var busy: Set<String> = []
    private(set) var errors: [String: String] = [:]
    var keepOffAfterRestart = Preferences.keepOffAfterRestart {
        didSet { Preferences.keepOffAfterRestart = keepOffAfterRestart }
    }

    let isSupported = PrivateAPI.canToggleDisplays

    @ObservationIgnored private let registry: DisplayRegistry
    @ObservationIgnored private let launchedAt: Date
    @ObservationIgnored private var wakeWindowEnds = Date.distantPast
    /// Holds off reconciliation briefly after launch or wake so WindowServer and Dock finish rebuilding displays/Spaces.
    @ObservationIgnored private var settleUntil: Date
    /// Between sleep and wake displays drop out of the list one by one; that darkness is not an emergency.
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    @ObservationIgnored private var rescueTask: Task<Void, Never>?
    @ObservationIgnored private var rescueID = UUID()
    @ObservationIgnored private var turnAllOnTask: Task<Bool, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(registry: DisplayRegistry) {
        self.registry = registry
        let now = Date()
        launchedAt = now
        settleUntil = now.addingTimeInterval(2)
    }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteSleep() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteWake() }
            })
        }
        // Let the display set settle after login before deciding about remembered displays.
        let launchSettle = settleUntil
        let stranded = Preferences.pendingReconnects
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            await self.recoverStrandedReconnects(stranded)
            if self.settleUntil <= launchSettle { self.settleUntil = .distantPast }
            self.registry.refresh()
        }
    }

    func canTurnOff(_ display: DisplayInfo) -> Bool {
        guard !display.isBuiltIn else { return false }
        return BlackOutPolicy.canTurnOff(
            display.id,
            in: registry.displays,
            id: \.id,
            isViewable: \.isViewable,
            isBuiltIn: \.isBuiltIn,
            isBusy: { busy.contains($0.uuid) }
        )
    }

    // MARK: - Off / on

    func turnOff(_ display: DisplayInfo, requiring requiredOnline: Set<String> = []) async {
        let uuid = display.uuid
        guard turnAllOnTask == nil, !busy.contains(uuid) else { return }
        busy.insert(uuid)
        defer { busy.remove(uuid) }
        await performTurnOff(display, requiring: requiredOnline)
    }

    private func performTurnOff(_ display: DisplayInfo, requiring requiredOnline: Set<String> = []) async {
        let uuid = display.uuid
        errors[uuid] = nil
        guard isSupported else { return fail(uuid, .unsupported) }
        guard !display.isBuiltIn else { return fail(uuid, .builtInDisplay) }
        guard canTurnOff(display) else { return fail(uuid, .lastDisplay) }

        let othersBefore = registry.displays.filter { $0.id != display.id }.compactMap { other in
            other.current.map { (id: other.id, mode: $0) }
        }
        let candidates = registry.displays.map {
            BlackOutPolicy.DisplayCandidate(
                id: $0.id,
                isMain: $0.isMain,
                isViewable: $0.isViewable,
                isMirrorTarget: $0.isMirrorTarget,
                isBusy: busy.contains($0.uuid)
            )
        }
        let newMain = BlackOutPolicy.replacementMain(turningOff: display.id, among: candidates)
        // Written before the call: if S-Display dies mid-transaction, the next launch still offers Turn On.
        remember(OffDisplayRecord(
            uuid: uuid, lastDisplayID: display.id, name: display.name,
            vendorID: display.vendorID, productID: display.productID, turnedOffAt: .now
        ))
        Log.blackOut.info("turning off \(display.name, privacy: .public) (\(display.id))")
        let result = await DisplayConfigurator.shared.setEnabled(
            false, display: display.id, newMain: newMain, option: .permanently,
            requiredOnline: requiredOnline, targetUUID: uuid
        )
        let gone = await registry.waitUntil(timeout: .seconds(5)) { !$0.contains { $0.uuid == uuid } }
        guard gone else {
            forget(uuid)
            return fail(uuid, .didNotTurnOff(display.name, result))
        }
        Log.blackOut.info("\(display.name, privacy: .public) is off (result \(result.rawValue))")
        await restoreModes(othersBefore)
    }

    func turnOn(_ record: OffDisplayRecord) async {
        let uuid = record.uuid
        guard turnAllOnTask == nil, !busy.contains(uuid) else { return }
        errors[uuid] = nil
        busy.insert(uuid)
        defer { busy.remove(uuid) }

        do {
            try await enableAndConfirm(record)
            forget(uuid)
        } catch {
            fail(uuid, error)
        }
    }

    private func enableAndConfirm(_ record: OffDisplayRecord) async throws(SDisplayError) {
        guard let id = resolveID(for: record) else { throw .unidentifiedDisplay(record.name) }
        Log.blackOut.info("turning on \(record.name, privacy: .public) (\(id))")
        let result = await DisplayConfigurator.shared.setEnabled(true, display: id, option: .permanently)
        guard await registry.waitUntil(timeout: .seconds(8), { $0.contains { $0.uuid == record.uuid } }) else {
            throw .didNotComeBack(record.name, result)
        }
    }

    /// Turns on every display S-Display turned off, plus any other disabled display WindowServer still lists.
    @discardableResult
    func turnAllOn() async -> Bool {
        if let turnAllOnTask { return await turnAllOnTask.value }
        let task = Task {
            defer { turnAllOnTask = nil }
            return await performTurnAllOn()
        }
        turnAllOnTask = task
        return await task.value
    }

    private func performTurnAllOn() async -> Bool {
        let allIDs = PrivateAPI.allDisplayIDs()
        let online = Set(DisplayEnumerator.onlineIDs())
        let known = Self.knownDisplays(allIDs: allIDs, online: online)
        let records = offRecords + Preferences.pendingReconnects
        var targets: [(id: CGDirectDisplayID, uuid: String?)] = []
        var reservedIDs: Set<CGDirectDisplayID> = []
        for record in records {
            guard let id = BlackOutPolicy.resolveDisplayID(for: record, among: known),
                  reservedIDs.insert(id).inserted, !busy.contains(record.uuid) else { continue }
            targets.append((id, record.uuid))
        }
        // Empty display pipes are listed too, with vendor 0; skip those. A built-in panel macOS turned off
        // itself (lid closed) is left alone unless S-Display turned it off (then it has a record above).
        for entry in known
        where entry.vendorID != 0 && CGDisplayIsBuiltin(entry.id) == 0 && !reservedIDs.contains(entry.id) {
            targets.append((entry.id, entry.uuid))
        }
        targets.removeAll { online.contains($0.id) }

        let uuids = Set(targets.compactMap(\.uuid))
        busy.formUnion(uuids)
        // One transaction per display: a display that was unplugged fails its own commit without blocking the rest.
        for target in targets {
            let result = await DisplayConfigurator.shared.setEnabled(true, display: target.id, option: .permanently)
            Log.blackOut.info("turn all on: display \(target.id) result \(result.rawValue)")
        }
        if !records.isEmpty || !targets.isEmpty {
            await registry.refreshNow()
        }
        var confirmed = true
        if !targets.isEmpty {
            // A disabled display has no UUID until it is back, so match by ID as well.
            confirmed = await registry.waitUntil(timeout: .seconds(8)) { displays in
                targets.allSatisfy { target in
                    displays.contains { display in
                        if let uuid = target.uuid { return display.uuid == uuid }
                        return display.id == target.id
                    }
                }
            }
        }
        busy.subtract(uuids)
        var pending = Preferences.pendingReconnects
        if !pending.isEmpty {
            pending.removeAll { !busy.contains($0.uuid) && registry.display(uuid: $0.uuid) != nil }
            Preferences.pendingReconnects = pending
        }

        for record in offRecords where !busy.contains(record.uuid) {
            if registry.display(uuid: record.uuid) != nil {
                forget(record.uuid)
            } else {
                fail(record.uuid, .didNotComeBack(record.name, .failure))
            }
        }
        return confirmed && offRecords.isEmpty && busy.isEmpty && Preferences.pendingReconnects.isEmpty
    }

    /// Drops a record without touching the display, e.g. for a monitor that has been unplugged for good.
    func forget(_ uuid: String) {
        offRecords.removeAll { $0.uuid == uuid }
        errors[uuid] = nil
        Preferences.offRecords = offRecords
    }

    /// Off then on again, so macOS re-reads the display's override file and rebuilds its mode list.
    /// `.forAppOnly` would not help here: measured on macOS 27, a display disabled that way stays off
    /// after the process is killed. So a marker in UserDefaults covers the blink instead, and the next
    /// launch turns a stranded display back on.
    func softReconnect(_ display: DisplayInfo) async throws {
        guard isSupported else { throw SDisplayError.unsupported }
        guard !display.isBuiltIn else { throw SDisplayError.builtInDisplay }
        guard canTurnOff(display) else { throw SDisplayError.needsAnotherDisplay }
        let uuid = display.uuid
        guard turnAllOnTask == nil, !busy.contains(uuid) else { throw SDisplayError.reconnectBusy }
        busy.insert(uuid)
        defer { busy.remove(uuid) }

        Log.blackOut.info("soft reconnect \(display.name, privacy: .public)")
        let record = try await beginBlink(display)
        // Never re-issue the enable: doing it during the 2–4 s link handshake restarts the handshake.
        try await enableAndConfirm(record)
        Preferences.pendingReconnects.removeAll { $0 == record }
    }

    /// First half of a soft reconnect: leaves the marker, then turns the display off.
    func beginBlink(_ display: DisplayInfo) async throws -> OffDisplayRecord {
        guard !display.isBuiltIn else { throw SDisplayError.builtInDisplay }
        let record = OffDisplayRecord(
            uuid: display.uuid, lastDisplayID: display.id, name: display.name,
            vendorID: display.vendorID, productID: display.productID, turnedOffAt: .now
        )
        Preferences.pendingReconnects = Preferences.pendingReconnects.filter { $0.uuid != record.uuid } + [record]
        _ = await DisplayConfigurator.shared.setEnabled(false, display: display.id, option: .permanently)
        guard await registry.waitUntil(timeout: .seconds(5), { !$0.contains { $0.uuid == record.uuid } }) else {
            Preferences.pendingReconnects.removeAll { $0 == record }
            throw SDisplayError.reconnectNotObserved(display.name)
        }
        return record
    }

    /// Turns on displays a previous run left dark in the middle of a soft reconnect.
    private func recoverStrandedReconnects(_ stranded: [OffDisplayRecord]) async {
        for record in stranded {
            guard turnAllOnTask == nil, !busy.contains(record.uuid),
                  Preferences.pendingReconnects.contains(record) else { continue }
            if registry.display(uuid: record.uuid) == nil {
                busy.insert(record.uuid)
                defer { busy.remove(record.uuid) }
                do {
                    try await enableAndConfirm(record)
                } catch {
                    fail(record.uuid, error)
                    continue
                }
            }
            Preferences.pendingReconnects.removeAll { $0 == record }
        }
    }

    // MARK: - Keeping records true

    /// Called after every display refresh.
    func displaysChanged() {
        if let reason = BlackOutPolicy.reconcileReason(
            now: Date(),
            asleep: asleep,
            settleUntil: settleUntil,
            wakeWindowEnds: wakeWindowEnds,
            launchedAt: launchedAt
        ) {
            reconcile(reason)
        }
        scheduleRescueIfNeeded()
    }

    private func reconcile(_ reason: ReconcileReason) {
        guard turnAllOnTask == nil else { return }
        for record in offRecords where !busy.contains(record.uuid) {
            let display = registry.display(uuid: record.uuid)
            let action = BlackOutPolicy.reconcile(
                isOnline: display != nil,
                reason: reason,
                keepOffAfterRestart: keepOffAfterRestart,
                safeToTurnOff: display.map(canTurnOff) ?? false
            )
            switch action {
            case .keep:
                continue
            case .forget:
                Log.blackOut.info("\(record.name, privacy: .public) is on again; forgetting it")
                forget(record.uuid)
            case .turnOffAgain:
                guard let display else { continue }
                let uuid = display.uuid
                busy.insert(uuid)
                Log.blackOut.info("\(record.name, privacy: .public) came back after \(String(describing: reason)); turning it off again")
                Task { [weak self] in
                    guard let self else { return }
                    defer { self.busy.remove(uuid) }
                    await self.performTurnOff(display)
                }
            }
        }
    }

    /// If nothing viewable is left (say the only lit display was unplugged), turn everything back on.
    /// Waking from sleep goes through a few seconds with no display listed while they re-enumerate,
    /// so the darkness must last: 5 s normally, 20 s right after a wake, and never while asleep.
    private func scheduleRescueIfNeeded() {
        guard !asleep, !offRecords.isEmpty, !registry.displays.contains(where: \.isViewable) else { return }
        guard rescueTask == nil else { return }
        let required = Date() < wakeWindowEnds ? 20 : 5
        let id = UUID()
        rescueID = id
        rescueTask = Task { [weak self] in
            defer { if self?.rescueID == id { self?.rescueTask = nil } }
            for second in 1 ... required {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, !self.asleep else { return }
                if DisplayEnumerator.hasViewableDisplay() {
                    Log.blackOut.notice("a display came back after \(second) s; no rescue needed")
                    return
                }
            }
            guard let self, !self.asleep else { return }
            Log.blackOut.notice("no visible display for \(required) s; turning everything back on")
            await self.turnAllOn()
        }
    }

    private func noteSleep() {
        guard !asleep else { return }
        Log.blackOut.notice("sleeping; rescue paused")
        asleep = true
        wakeTask?.cancel()
        wakeTask = nil
        rescueTask?.cancel()
        rescueTask = nil
    }

    private func noteWake() {
        if asleep { Log.blackOut.notice("woke; re-checking turned-off displays") }
        asleep = false
        let now = Date()
        wakeWindowEnds = now.addingTimeInterval(30)
        let wakeSettle = now.addingTimeInterval(3)
        settleUntil = max(settleUntil, wakeSettle)
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, !self.asleep else { return }
            if self.settleUntil <= wakeSettle { self.settleUntil = .distantPast }
            self.registry.refresh()
            // Settle records kept while the display set was still coming back.
            try? await Task.sleep(for: .seconds(28))
            guard !Task.isCancelled, !self.asleep else { return }
            self.registry.refresh()
        }
    }

    // MARK: - Helpers

    private func remember(_ record: OffDisplayRecord) {
        offRecords.removeAll { $0.uuid == record.uuid }
        offRecords.append(record)
        Preferences.offRecords = offRecords
    }

    private static func knownDisplays(allIDs: [CGDirectDisplayID], online: Set<CGDirectDisplayID>) -> [BlackOutPolicy.KnownDisplay] {
        allIDs.map { id in
            BlackOutPolicy.KnownDisplay(
                id: id,
                uuid: DisplayEnumerator.uuid(of: id),
                vendorID: CGDisplayVendorNumber(id),
                productID: CGDisplayModelNumber(id),
                isOnline: online.contains(id)
            )
        }
    }

    /// Finds a (possibly disabled) display in SkyLight's list without matching an unrelated online display.
    private func resolveID(for record: OffDisplayRecord) -> CGDirectDisplayID? {
        let known = Self.knownDisplays(allIDs: PrivateAPI.allDisplayIDs(), online: Set(DisplayEnumerator.onlineIDs()))
        return BlackOutPolicy.resolveDisplayID(for: record, among: known)
    }

    /// macOS re-applies the arrangement it stored for the smaller display set, which can change the
    /// remaining displays' modes (Crisp issue #108); put back any that moved.
    private func restoreModes(_ before: [(id: CGDirectDisplayID, mode: RawMode)]) async {
        try? await Task.sleep(for: .milliseconds(500))
        for (id, mode) in before {
            guard let now = CGDisplayCopyDisplayMode(id).map(RawMode.init(cgMode:)), !now.hasSameShape(as: mode) else { continue }
            Log.blackOut.info("display \(id) moved to \(now.width)×\(now.height); restoring \(mode.width)×\(mode.height)")
            _ = await DisplayConfigurator.shared.apply(mode, to: id)
        }
    }

    private func fail(_ uuid: String, _ error: SDisplayError) {
        errors[uuid] = error.localizedDescription
        Log.blackOut.error("\(error.localizedDescription, privacy: .public)")
    }
}
