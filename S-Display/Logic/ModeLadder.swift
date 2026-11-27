import Foundation

/// One display mode reduced to plain values, from CoreGraphics (`CGDisplayMode`) or,
/// for modes CoreGraphics hides, from SkyLight's private mode list.
struct RawMode: Codable, Hashable, Sendable {
    enum Source: Codable, Hashable, Sendable {
        case coreGraphics(ioModeID: Int32)
        case skyLight(modeNumber: Int32)
    }

    /// Logical ("looks like") size in points.
    let width: Int
    let height: Int
    /// Backing framebuffer size in pixels.
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let usableForDesktop: Bool
    let source: Source
    var isNative = false
    var isDefault = false

    var isHiDPI: Bool { pixelWidth == width * 2 && pixelHeight == height * 2 }
    var is1x: Bool { pixelWidth == width && pixelHeight == height }

    var framebufferPixels: Double { Double(pixelWidth) * Double(pixelHeight) }

    /// Bytes for one tightly packed 32-bit surface. WindowServer may use other formats and multiple buffers.
    var surfaceMiB: Double { framebufferPixels * 4 / 1_048_576 }

    /// Same geometry and refresh rate, whatever list the mode came from.
    func hasSameShape(as other: RawMode) -> Bool {
        width == other.width && height == other.height
            && pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
            && abs(refreshRate - other.refreshRate) < 0.5
    }
}

/// One position of the UI-size slider: a HiDPI "looks like" size at the best refresh rate on offer.
struct ModeStop: Hashable, Sendable, Identifiable {
    let mode: RawMode

    var width: Int { mode.width }
    var height: Int { mode.height }
    var id: String { "\(width)x\(height)" }
}

enum ModeLadder {
    private struct SizeKey: Hashable {
        let width: Int
        let height: Int
    }

    /// Prefer a driver-marked native timing. Older drivers may only expose unmarked 1x modes.
    static func nativeSize(of modes: [RawMode]) -> (width: Int, height: Int)? {
        if let native = modes.first(where: { $0.isNative && $0.pixelWidth > 0 && $0.pixelHeight > 0 }) {
            return (native.pixelWidth, native.pixelHeight)
        }
        var largest: (width: Int, height: Int, area: Int)?
        for mode in modes where mode.is1x && mode.usableForDesktop && mode.width > 0 && mode.height > 0 {
            let area = mode.width * mode.height
            if largest == nil || area > largest!.area {
                largest = (mode.width, mode.height, area)
            }
        }
        return largest.map { ($0.width, $0.height) }
    }

    /// HiDPI stops with the panel's aspect ratio, from `minScale`×native up to native looks-like width,
    /// one per size, sorted from the largest text (smallest looks-like size) to the most space.
    /// Per size the refresh rate prefers `preferredRefresh`, then the highest, and CoreGraphics
    /// modes win over SkyLight-only twins at the same rate.
    static func stops(from modes: [RawMode], native: (width: Int, height: Int)? = nil, preferredRefresh: Double?, minScale: Double = 0.5) -> [ModeStop] {
        guard let native = native ?? nativeSize(of: modes), native.width > 0, native.height > 0 else { return [] }
        let aspect = Double(native.width) / Double(native.height)
        let minWidth = Int((Double(native.width) * minScale).rounded())

        var best: [SizeKey: RawMode] = [:]
        for mode in modes where mode.isHiDPI && mode.usableForDesktop {
            guard mode.height > 0, mode.width >= minWidth, mode.width <= native.width,
                  abs(Double(mode.width) / Double(mode.height) - aspect) < 0.01 else { continue }
            let key = SizeKey(width: mode.width, height: mode.height)
            if let current = best[key], !isBetter(mode, than: current, preferredRefresh: preferredRefresh) { continue }
            best[key] = mode
        }
        return best.values
            .sorted { ($0.width, $0.height) < ($1.width, $1.height) }
            .map(ModeStop.init(mode:))
    }

    /// The driver may mark a 1x or HiDPI mode as default, including sizes outside the slider.
    static func defaultMode(in modes: [RawMode], preferredRefresh: Double?) -> RawMode? {
        var best: RawMode?
        for mode in modes where mode.isDefault && mode.usableForDesktop {
            if let best, !isBetter(mode, than: best, preferredRefresh: preferredRefresh) { continue }
            best = mode
        }
        return best
    }

    /// Index of the stop showing the current mode (same looks-like size, HiDPI).
    static func index(of current: RawMode?, in stops: [ModeStop]) -> Int? {
        guard let current, current.isHiDPI else { return nil }
        return stops.firstIndex { $0.width == current.width && $0.height == current.height }
    }

    /// Compare the slider's HiDPI choices with native 1x, which can offer the same desktop
    /// workspace using one quarter of the backing pixels on lower-density panels.
    static func recommendedMode(stops: [ModeStop], modes: [RawMode], native: (width: Int, height: Int)?,
                                physicalWidthMM: Double?, defaultMode: RawMode?, currentHz: Double?) -> RawMode? {
        guard let native, native.width > 0, native.height > 0 else { return nil }
        var candidates = stops.map(\.mode)
        var native1x: RawMode?
        for mode in modes where mode.usableForDesktop && mode.is1x && mode.width == native.width && mode.height == native.height {
            if let best = native1x, !isBetter(mode, than: best, preferredRefresh: currentHz) { continue }
            native1x = mode
        }
        if let native1x { candidates.append(native1x) }

        let target: Double
        if let physicalWidthMM, physicalWidthMM.isFinite, physicalWidthMM > 0 {
            target = physicalWidthMM / 25.4 * 110
        } else if let defaultMode, defaultMode.width > 0 {
            target = Double(defaultMode.width)
        } else {
            return nil
        }

        // Stay within 12% of the target logical width. With a sparse ladder, fall back
        // to the nearest available size instead of trading away arbitrary desktop space.
        func distance(_ mode: RawMode) -> Double { abs(Double(mode.width) - target) }
        guard let closest = candidates.map(distance).min() else { return nil }
        let tolerance = max(0.12 * target, closest)
        func refreshLoss(_ mode: RawMode) -> Double {
            guard let currentHz, currentHz > 0 else { return 0 }
            guard mode.refreshRate > 0 else { return .infinity }
            return mode.refreshRate >= currentHz - 0.5 ? 0 : currentHz - mode.refreshRate
        }
        func rank(_ mode: RawMode) -> (Double, Int, Double, Double) {
            let matchesPanel = mode.pixelWidth == native.width && mode.pixelHeight == native.height
            return (refreshLoss(mode), matchesPanel ? 0 : 1, mode.framebufferPixels, distance(mode))
        }
        return candidates.lazy.filter { distance($0) <= tolerance }.min { rank($0) < rank($1) }
    }

    /// Text size relative to the panel's native 1x mode, in percent.
    static func textScalePercent(of stop: ModeStop, nativeWidth: Int) -> Int {
        Int((Double(nativeWidth) / Double(stop.width) * 100).rounded())
    }

    private static func isBetter(_ candidate: RawMode, than current: RawMode, preferredRefresh: Double?) -> Bool {
        if let preferredRefresh {
            let candidatePreferred = abs(candidate.refreshRate - preferredRefresh) < 0.5
            let currentPreferred = abs(current.refreshRate - preferredRefresh) < 0.5
            if candidatePreferred != currentPreferred { return candidatePreferred }
        }
        if abs(candidate.refreshRate - current.refreshRate) >= 0.5 {
            return candidate.refreshRate > current.refreshRate
        }
        if case .coreGraphics = candidate.source, case .skyLight = current.source { return true }
        return false
    }
}
