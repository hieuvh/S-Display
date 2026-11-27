import Testing

@MainActor
struct ResolutionTrialTests {
    let before = RawMode(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160,
                         refreshRate: 120, usableForDesktop: true, source: .coreGraphics(ioModeID: 1))
    let after = RawMode(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880,
                        refreshRate: 60, usableForDesktop: true, source: .skyLight(modeNumber: 2))

    @Test(arguments: [true, false])
    func keepOrRevert(_ keep: Bool) async {
        var live = before
        var phases: [ResolutionTrial.Phase] = []
        await ResolutionTrial.run(previous: before, requested: after) { live } apply: { mode, phase in
            phases.append(phase)
            live = mode
            return true
        } confirm: { keep }
        #expect(live == (keep ? after : before))
        #expect(phases == [.preview, keep ? .keep : .revert])
    }

    @Test func failedCommitRestoresPreviousMode() async {
        var live = before
        await ResolutionTrial.run(previous: before, requested: after) { live } apply: { mode, phase in
            live = mode
            return phase != .keep
        } confirm: { true }
        #expect(live == before)
    }

    @Test func unplugDuringTrialSkipsCommitAndRevert() async {
        var live: RawMode? = before
        var phases: [ResolutionTrial.Phase] = []
        await ResolutionTrial.run(previous: before, requested: after) { live } apply: { mode, phase in
            phases.append(phase)
            live = mode
            return true
        } confirm: {
            live = nil
            return true
        }
        #expect(phases == [.preview])
    }
}
