import ColorSync
import CoreGraphics
import Foundation
import IOKit.graphics

/// Snapshot of one online display, rebuilt on every display reconfiguration.
struct DisplayInfo: Identifiable, Hashable, Sendable {
    let id: CGDirectDisplayID
    let uuid: String
    let name: String
    let vendorID: UInt32
    let productID: UInt32
    let isMain: Bool
    let isBuiltIn: Bool
    /// The display this one mirrors, or 0.
    let mirrorsDisplay: CGDirectDisplayID
    let physicalWidthMM: Double?
    let physicalHeightMM: Double?
    /// Automatically detected panel diagonal before applying a manual size.
    let detectedDiagonalInches: Double?
    /// True when the physical size comes from the user's choice rather than EDID.
    let hasCustomSize: Bool
    let nativeWidth: Int
    let nativeHeight: Int
    let defaultMode: RawMode?
    let current: RawMode?
    /// HiDPI sizes for the UI-size slider, largest text first. Empty until full mode enumeration runs.
    let stops: [ModeStop]
    /// True once the full list of slider stops has been enumerated.
    let hasModes: Bool
    /// Cached derived values so UI renders read them in O(1).
    let currentStopIndex: Int?
    let recommendedMode: RawMode?
    let pixelsPerInch: Int?
    let diagonalInches: Double?

    var isViewable: Bool { BlackOutPolicy.isViewable(vendor: vendorID) }
    var isMirrorTarget: Bool { mirrorsDisplay != 0 }

    init(
        id: CGDirectDisplayID,
        uuid: String,
        name: String,
        vendorID: UInt32,
        productID: UInt32,
        isMain: Bool,
        isBuiltIn: Bool = false,
        mirrorsDisplay: CGDirectDisplayID,
        physicalWidthMM: Double?,
        physicalHeightMM: Double?,
        detectedDiagonalInches: Double?,
        customDiagonal: Double?,
        nativeWidth: Int,
        nativeHeight: Int,
        defaultMode: RawMode?,
        recommendedMode: RawMode?,
        current: RawMode?,
        stops: [ModeStop],
        hasModes: Bool = true
    ) {
        self.id = id
        self.uuid = uuid
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.isMain = isMain
        self.isBuiltIn = isBuiltIn
        self.mirrorsDisplay = mirrorsDisplay
        self.physicalWidthMM = physicalWidthMM
        self.physicalHeightMM = physicalHeightMM
        self.detectedDiagonalInches = detectedDiagonalInches
        self.hasCustomSize = customDiagonal != nil
        self.nativeWidth = nativeWidth
        self.nativeHeight = nativeHeight
        self.defaultMode = defaultMode
        self.current = current
        self.stops = stops
        self.hasModes = hasModes
        currentStopIndex = ModeLadder.index(of: current, in: stops)
        self.recommendedMode = recommendedMode
        if let physicalWidthMM, physicalWidthMM > 0, nativeWidth > 0 {
            pixelsPerInch = Int((Double(nativeWidth) / (physicalWidthMM / 25.4)).rounded())
        } else {
            pixelsPerInch = nil
        }
        if let customDiagonal {
            diagonalInches = customDiagonal
        } else if let physicalWidthMM, let physicalHeightMM {
            diagonalInches = ScreenGeometry.diagonalInches(widthMM: physicalWidthMM, heightMM: physicalHeightMM)
        } else {
            diagonalInches = nil
        }
    }
}

extension RawMode {
    init(cgMode mode: CGDisplayMode) {
        self.init(
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            usableForDesktop: mode.isUsableForDesktopGUI(),
            source: .coreGraphics(ioModeID: mode.ioDisplayModeID),
            isNative: mode.ioFlags & UInt32(kDisplayModeNativeFlag) != 0,
            isDefault: mode.ioFlags & UInt32(kDisplayModeDefaultFlag) != 0
        )
    }
}

/// Reads displays and their modes. Thread-safe; used from the main actor and the configuration queue.
enum DisplayEnumerator {
    private static var modeOptions: CFDictionary {
        [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    }

    static func onlineIDs() -> [CGDirectDisplayID] {
        withUnsafeTemporaryAllocation(of: CGDirectDisplayID.self, capacity: 32) { buffer in
            var count: UInt32 = 0
            guard let base = buffer.baseAddress,
                  CGGetOnlineDisplayList(UInt32(buffer.count), base, &count) == .success else { return [] }
            return Array(buffer.prefix(Int(count)))
        }
    }

    static func onlineDisplays(includeModes: Bool = true) -> [DisplayInfo] {
        let panelRecords = connectedEDIDs()
        return onlineIDs().map { info(for: $0, includeModes: includeModes, panelRecords: panelRecords) }
    }

    /// Apple Silicon exposes the raw EDID on transport services, separately from CoreDisplay.
    private static func connectedEDIDs() -> [DisplayEDID] {
        var iterator: io_iterator_t = 0
        let matching = [kIOPropertyExistsMatchKey: "EDID"] as CFDictionary
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var records: [DisplayEDID] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let data = IORegistryEntryCreateCFProperty(service, "EDID" as CFString, nil, 0)?.takeRetainedValue() as? Data,
               let record = DisplayEDID(data) {
                records.append(record)
            }
        }
        return records
    }

    /// Cheap zero-allocation check used by the blackout rescue, without building full snapshots.
    static func hasViewableDisplay() -> Bool {
        withUnsafeTemporaryAllocation(of: CGDirectDisplayID.self, capacity: 32) { buffer in
            var count: UInt32 = 0
            guard let base = buffer.baseAddress,
                  CGGetOnlineDisplayList(UInt32(buffer.count), base, &count) == .success else { return false }
            for index in 0 ..< Int(count) {
                if BlackOutPolicy.isViewable(vendor: CGDisplayVendorNumber(buffer[index])) {
                    return true
                }
            }
            return false
        }
    }

    static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private static func info(for display: CGDirectDisplayID, includeModes: Bool, panelRecords: [DisplayEDID]) -> DisplayInfo {
        let info = PrivateAPI.displayInfo(display)
        let current = CGDisplayCopyDisplayMode(display).map(RawMode.init(cgMode:))
        let modes = includeModes ? modes(for: display) : []
        let native: (width: Int, height: Int)?
        if let width = info["kCGDisplayPixelWidth"] as? Int, let height = info["kCGDisplayPixelHeight"] as? Int,
           width > 0, height > 0 {
            native = (width, height)
        } else {
            native = ModeLadder.nativeSize(of: modes) ?? current.flatMap { $0.isNative ? ($0.pixelWidth, $0.pixelHeight) : nil }
        }
        let uuid = uuid(of: display) ?? "display-\(display)"
        let vendor = CGDisplayVendorNumber(display)
        let product = CGDisplayModelNumber(display)
        let directEDID = (info["IODisplayEDID"] as? Data).flatMap(DisplayEDID.init)
        let reportedSize = CGSize(width: info["DisplayHorizontalImageSize"] as? Double ?? 0,
                                  height: info["DisplayVerticalImageSize"] as? Double ?? 0)
        let mirror = CGDisplayMirrorsDisplay(display)
        let detectedSize = directEDID?.imageSize
            ?? DisplayEDID.imageSize(in: panelRecords, vendor: vendor, product: product, serial: CGDisplaySerialNumber(display))
            ?? ScreenGeometry.validSize(reportedSize)
            ?? (mirror == 0 ? ScreenGeometry.validSize(CGDisplayScreenSize(display)) : nil)
        let detectedDiagonal = detectedSize.map { ScreenGeometry.diagonalInches(widthMM: $0.width, heightMM: $0.height) }
        let customDiagonal = Preferences.screenSizeOverrides[uuid].flatMap { (10...100).contains($0) ? $0 : nil }
        var physical = customDiagonal == nil ? detectedSize : nil
        if let customDiagonal, let native {
            let size = ScreenGeometry.physicalSize(diagonalInches: customDiagonal, pixelWidth: native.width, pixelHeight: native.height)
            physical = CGSize(width: size.width, height: size.height)
        }

        let stops = ModeLadder.stops(from: modes, native: native, preferredRefresh: current?.refreshRate)
        let defaultMode = ModeLadder.defaultMode(in: modes, preferredRefresh: current?.refreshRate)
        return DisplayInfo(
            id: display,
            uuid: uuid,
            name: name(from: info) ?? "Display \(display)",
            vendorID: vendor,
            productID: product,
            isMain: CGDisplayIsMain(display) != 0,
            isBuiltIn: CGDisplayIsBuiltin(display) != 0,
            mirrorsDisplay: mirror,
            physicalWidthMM: physical.map { Double($0.width) },
            physicalHeightMM: physical.map { Double($0.height) },
            detectedDiagonalInches: detectedDiagonal,
            customDiagonal: customDiagonal,
            nativeWidth: native?.width ?? 0,
            nativeHeight: native?.height ?? 0,
            defaultMode: defaultMode,
            recommendedMode: ModeLadder.recommendedMode(stops: stops, modes: modes, native: native,
                                                       physicalWidthMM: physical.map { Double($0.width) }, defaultMode: defaultMode,
                                                       currentHz: current?.refreshRate),
            current: current,
            stops: stops,
            hasModes: includeModes
        )
    }

    private struct ModeDimensions: Hashable {
        let width: Int
        let height: Int
        let pixelWidth: Int
        let pixelHeight: Int
    }

    /// CoreGraphics modes plus the SkyLight-only ones CoreGraphics hides.
    static func modes(for display: CGDirectDisplayID) -> [RawMode] {
        var combined = ((CGDisplayCopyAllDisplayModes(display, modeOptions) as? [CGDisplayMode]) ?? [])
            .map(RawMode.init(cgMode:))
        var cgByDimensions: [ModeDimensions: [(refreshRate: Double, usableForDesktop: Bool)]] = [:]
        cgByDimensions.reserveCapacity(combined.count)
        for mode in combined {
            let key = ModeDimensions(
                width: mode.width,
                height: mode.height,
                pixelWidth: mode.pixelWidth,
                pixelHeight: mode.pixelHeight
            )
            cgByDimensions[key, default: []].append((mode.refreshRate, mode.usableForDesktop))
        }

        let skyLight = PrivateAPI.skyLightModes(for: display)
        for mode in skyLight {
            let key = ModeDimensions(
                width: mode.width,
                height: mode.height,
                pixelWidth: mode.pixelWidth,
                pixelHeight: mode.pixelHeight
            )
            let covered = cgByDimensions[key]?.contains {
                abs($0.refreshRate - mode.refreshRate) < 0.5 && ($0.usableForDesktop || !mode.usableForDesktop)
            } ?? false
            if !covered {
                combined.append(mode)
            }
        }
        return combined
    }

    /// Finds the live `CGDisplayMode` for `mode` by shape; mode IDs get renumbered whenever the list is rebuilt.
    static func cgDisplayMode(matching mode: RawMode, on display: CGDirectDisplayID) -> CGDisplayMode? {
        guard let allModes = CGDisplayCopyAllDisplayModes(display, modeOptions) as? [CGDisplayMode] else { return nil }
        let preferredIOModeID: Int32? = if case let .coreGraphics(ioModeID) = mode.source { ioModeID } else { nil }
        var firstUsable: CGDisplayMode?
        var firstMatch: CGDisplayMode?

        for candidate in allModes {
            guard candidate.width == mode.width,
                  candidate.height == mode.height,
                  candidate.pixelWidth == mode.pixelWidth,
                  candidate.pixelHeight == mode.pixelHeight,
                  abs(candidate.refreshRate - mode.refreshRate) < 0.5 else { continue }
            let usable = candidate.isUsableForDesktopGUI()
            if let preferredIOModeID, candidate.ioDisplayModeID == preferredIOModeID, usable {
                return candidate
            }
            if usable, firstUsable == nil { firstUsable = candidate }
            if firstMatch == nil { firstMatch = candidate }
        }
        return firstUsable ?? firstMatch
    }

    private static func name(from info: [String: Any]) -> String? {
        guard let names = info["DisplayProductName"] as? [String: String], !names.isEmpty else { return nil }
        return names["en_US"] ?? names.values.sorted().first
    }
}
