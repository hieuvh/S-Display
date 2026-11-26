import Foundation

/// Display override files that add HiDPI modes, the way BetterDisplay's Flexible Scaling
/// and Crisp's Smooth Scaling do. Ladder and encoding adapted from Crisp's HiDPIService (MIT).
enum OverridePlist {
    static let directory = "/Library/Displays/Contents/Resources/Overrides"
    static let ownershipKey = "SDisplayOverride"
    static let scaleResolutionsKey = "scale-resolutions"

    static func path(vendor: UInt32, product: UInt32) -> String {
        String(format: "%@/DisplayVendorID-%x/DisplayProductID-%x", directory, vendor, product)
    }

    /// Looks-like sizes from native width down to `minScale`×native in `step`-point steps
    /// (BetterDisplay's grid), height following the panel's aspect ratio. Native first.
    static func ladder(nativeWidth: Int, nativeHeight: Int, minScale: Double = 0.5, step: Int = 16) -> [(width: Int, height: Int)] {
        guard nativeWidth > 0, nativeHeight > 0, step > 0 else { return [] }
        let minWidth = Int((Double(nativeWidth) * minScale).rounded())
        var sizes: [(width: Int, height: Int)] = []
        if nativeWidth >= minWidth {
            sizes.reserveCapacity((nativeWidth - minWidth) / step + 1)
        }
        var width = nativeWidth
        while width >= minWidth {
            let height = Int((Double(width) * Double(nativeHeight) / Double(nativeWidth)).rounded())
            if width >= 800, height >= 600 { sizes.append((width, height)) }
            width -= step
        }
        return sizes
    }

    /// Number of entries `ladder(...)` would produce, without allocating the array.
    static func ladderCount(nativeWidth: Int, nativeHeight: Int, minScale: Double = 0.5, step: Int = 16) -> Int {
        guard nativeWidth > 0, nativeHeight > 0, step > 0 else { return 0 }
        let minWidth = Int((Double(nativeWidth) * minScale).rounded())
        var count = 0
        var width = nativeWidth
        while width >= minWidth {
            let height = Int((Double(width) * Double(nativeHeight) / Double(nativeWidth)).rounded())
            if width >= 800, height >= 600 { count += 1 }
            width -= step
        }
        return count
    }

    /// `scale-resolutions` entries for the ladder: each is the 2× backing size of one looks-like size.
    static func scaleResolutions(nativeWidth: Int, nativeHeight: Int) -> [Data] {
        ladder(nativeWidth: nativeWidth, nativeHeight: nativeHeight)
            .map { encode(backingWidth: $0.width * 2, backingHeight: $0.height * 2) }
    }

    /// 8 bytes: backing width then backing height, each a big-endian UInt32.
    static func encode(backingWidth: Int, backingHeight: Int) -> Data {
        var bytes = Data(capacity: 8)
        withUnsafeBytes(of: UInt32(backingWidth).bigEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(backingHeight).bigEndian) { bytes.append(contentsOf: $0) }
        return bytes
    }

    static func decode(_ entry: Data) -> (backingWidth: Int, backingHeight: Int)? {
        guard entry.count >= 8 else { return nil }
        return entry.withUnsafeBytes { raw in
            let width = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
            let height = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            return (width, height)
        }
    }

    /// XML plist with `scale-resolutions` replaced; any other keys already in the file are kept.
    static func makePlist(merging existing: [String: Any]?, scaleResolutions: [Data], markOwnership: Bool = false) throws -> Data {
        var plist = existing ?? [:]
        if markOwnership { plist[ownershipKey] = existing == nil ? "created" : "replaced" }
        plist[scaleResolutionsKey] = scaleResolutions
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// Rebuild the file from its original and compare before offering to remove or restore it.
    /// Older releases wrote the same XML without an ownership marker.
    static func managedEntryCount(data: Data?, original: Data?) -> Int {
        guard let data, data != original, let plist = read(data) else { return 0 }
        let entries = scaleResolutions(in: plist)
        guard let first = entries.first.flatMap(decode),
              (1...65536).contains(first.backingWidth), (1...65536).contains(first.backingHeight),
              entries == scaleResolutions(nativeWidth: first.backingWidth / 2, nativeHeight: first.backingHeight / 2)
        else { return 0 }
        let originalPlist = original.flatMap(read)
        guard original == nil || originalPlist != nil else { return 0 }
        let expected = try? makePlist(merging: originalPlist, scaleResolutions: entries, markOwnership: plist[ownershipKey] != nil)
        return expected == data ? entries.count : 0
    }

    static func read(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    static func scaleResolutions(in plist: [String: Any]?) -> [Data] {
        (plist?[scaleResolutionsKey] as? [Data]) ?? []
    }
}
