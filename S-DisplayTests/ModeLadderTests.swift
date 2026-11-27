import Foundation
import Testing

struct ModeLadderTests {
    private func cg(_ w: Int, _ h: Int, scale: Int = 2, hz: Double = 60, usable: Bool = true, id: Int32 = 1) -> RawMode {
        RawMode(width: w, height: h, pixelWidth: w * scale, pixelHeight: h * scale, refreshRate: hz,
                usableForDesktop: usable, source: .coreGraphics(ioModeID: id))
    }

    private func sky(_ w: Int, _ h: Int, hz: Double = 60, usable: Bool = true, number: Int32 = 99) -> RawMode {
        RawMode(width: w, height: h, pixelWidth: w * 2, pixelHeight: h * 2, refreshRate: hz,
                usableForDesktop: usable, source: .skyLight(modeNumber: number))
    }

    /// Roughly what macOS 27 reports for the ROG PG279Q (1440p over HDMI).
    private var rogModes: [RawMode] {
        [
            cg(2560, 1440, scale: 1), cg(1920, 1080, scale: 1),
            cg(960, 540), cg(1024, 576), cg(1280, 720),
            cg(640, 360, usable: false),
            sky(1344, 756), sky(1600, 900), sky(1920, 1080), sky(2048, 1152),
            sky(2560, 1440, hz: 50), sky(2560, 1440, hz: 60),
        ]
    }

    @Test func nativeSizeIsLargest1xMode() {
        let native = ModeLadder.nativeSize(of: rogModes)
        #expect(native?.width == 2560 && native?.height == 1440)
    }

    @Test func panelGeometryWinsOverLargerScaledModes() {
        var native = cg(1280, 720)
        native.isNative = true
        let modes = [cg(3840, 2160, scale: 1), native, cg(1920, 1080), cg(3008, 1692)]
        #expect(ModeLadder.nativeSize(of: modes)?.width == 2560)
        #expect(ModeLadder.stops(from: modes, preferredRefresh: 60).map(\.width) == [1280, 1920])
        #expect(ModeLadder.stops(from: Array(modes.dropFirst(2)), native: (2560, 1440), preferredRefresh: 60).map(\.width) == [1920])
    }

    @Test func resetUsesOnlyUsableDriverDefaultsIncluding1x() {
        var standard = cg(2560, 1440, scale: 1)
        standard.isDefault = true
        var fast = cg(2560, 1440, scale: 1, hz: 120)
        fast.isDefault = true
        var unusable = cg(1920, 1080, usable: false)
        unusable.isDefault = true
        let modes = [unusable, cg(1920, 1080), fast, standard]
        #expect(ModeLadder.defaultMode(in: modes, preferredRefresh: 60) == standard)
        #expect(ModeLadder.defaultMode(in: [unusable, cg(1920, 1080)], preferredRefresh: nil) == nil)
    }

    @Test func stopsIncludeHiddenSkyLightSizesFromHalfToNative() {
        let stops = ModeLadder.stops(from: rogModes, preferredRefresh: 60)
        #expect(stops.map(\.width) == [1280, 1344, 1600, 1920, 2048, 2560])
        #expect(stops.last?.mode.refreshRate == 60)
        #expect(stops.allSatisfy { $0.mode.isHiDPI })
    }

    @Test func stopsSkipOtherAspectRatiosAndUnusableModes() {
        let modes = rogModes + [cg(1600, 1200), cg(2304, 1296, usable: false)]
        let stops = ModeLadder.stops(from: modes, preferredRefresh: 60)
        #expect(!stops.contains { $0.height == 1200 })
        #expect(!stops.contains { $0.width == 2304 })
    }

    @Test func refreshPrefersCurrentRateThenHighest() {
        let modes = [cg(3840, 2160, scale: 1, hz: 144), cg(1920, 1080, hz: 60, id: 1), cg(1920, 1080, hz: 144, id: 2)]
        #expect(ModeLadder.stops(from: modes, preferredRefresh: 60).first?.mode.refreshRate == 60)
        #expect(ModeLadder.stops(from: modes, preferredRefresh: nil).first?.mode.refreshRate == 144)
    }

    @Test func coreGraphicsWinsOverSkyLightAtSameRate() {
        let modes = [cg(2560, 1440, scale: 1), sky(1920, 1080), cg(1920, 1080)]
        let stop = ModeLadder.stops(from: modes, preferredRefresh: 60).first
        guard case .coreGraphics = stop?.mode.source else {
            Issue.record("expected the CoreGraphics mode")
            return
        }
    }

    @Test func higherRateSkyLightTwinBeatsLowRateCoreGraphicsMode() {
        let modes = [cg(3840, 2160, scale: 1, hz: 144), cg(1920, 1080, hz: 60), sky(1920, 1080, hz: 144)]
        let stop = ModeLadder.stops(from: modes, preferredRefresh: 144).first
        #expect(stop?.mode.refreshRate == 144)
    }

    @Test func currentIndexMatchesOnlyHiDPIModes() {
        let stops = ModeLadder.stops(from: rogModes, preferredRefresh: 60)
        #expect(ModeLadder.index(of: sky(1920, 1080), in: stops) == 3)
        #expect(ModeLadder.index(of: cg(2560, 1440, scale: 1), in: stops) == nil)
    }

    private func recommend(_ modes: [RawMode], panel: (width: Int, height: Int) = (2560, 1440),
                           mm: Double? = 600, hz: Double? = 60) -> RawMode? {
        let stops = ModeLadder.stops(from: modes, native: panel, preferredRefresh: hz)
        return ModeLadder.recommendedMode(stops: stops, modes: modes, native: panel, physicalWidthMM: mm,
                                          defaultMode: ModeLadder.defaultMode(in: modes, preferredRefresh: hz), currentHz: hz)
    }

    @Test func native1440pKeepsWorkspaceWithQuarterOfHiDPIPixels() throws {
        let mode = try #require(recommend(rogModes))
        #expect(mode.is1x && mode.width == 2560)
        #expect(mode.framebufferPixels * 4 == cg(2560, 1440).framebufferPixels)
        #expect(mode.surfaceMiB == 14.0625)
    }

    @Test func fiveKPrefersPanelMatchedHiDPIWithinComfortRange() {
        let modes = [cg(2304, 1296), cg(2560, 1440), cg(5120, 2880, scale: 1)]
        #expect(recommend(modes, panel: (5120, 2880)) == modes[1])
    }

    @Test func avoidsDroppingRefreshForSmallerBuffer() {
        let modes = [cg(2560, 1440, scale: 1, hz: 60), cg(2560, 1440, hz: 120)]
        #expect(recommend(modes, hz: 120) == modes[1])
        #expect(recommend(modes, hz: 60) == modes[0])
    }

    @Test func neverPicksUnsupportedNativeOrUncomfortablySmallDesktopToSavePixels() {
        let modes = [cg(2560, 1440, scale: 1, usable: false), cg(1280, 720), cg(2560, 1440)]
        #expect(recommend(modes) == modes[2])
        #expect(recommend([]) == nil)
    }

    @Test func missingSizeUsesReportedDefaultAsWorkspaceTarget() {
        var standard = cg(1920, 1080)
        standard.isDefault = true
        #expect(recommend([standard, cg(2560, 1440)], panel: (3840, 2160), mm: nil) == standard)
        #expect(recommend(rogModes, mm: nil) == nil)
        #expect(recommend(rogModes, mm: .nan) == nil)
    }

    @Test func textScaleIsRelativeToNative1x() {
        let stop = ModeStop(mode: cg(2304, 1296))
        #expect(ModeLadder.textScalePercent(of: stop, nativeWidth: 2560) == 111)
        #expect(ModeLadder.textScalePercent(of: ModeStop(mode: cg(1920, 1080)), nativeWidth: 3840) == 200)
    }
}
