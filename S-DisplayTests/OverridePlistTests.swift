import Foundation
import Testing

struct OverridePlistTests {
    @Test func ladderFor1440pHas81Stops() {
        let ladder = OverridePlist.ladder(nativeWidth: 2560, nativeHeight: 1440)
        #expect(ladder.count == 81)
        #expect(ladder.first?.width == 2560 && ladder.first?.height == 1440)
        #expect(ladder.last?.width == 1280 && ladder.last?.height == 720)
        #expect(ladder.allSatisfy { $0.width % 16 == 0 })
        #expect(ladder.allSatisfy { abs(Double($0.width) / Double($0.height) - 16.0 / 9.0) < 0.01 })
    }

    @Test func ladderFor4KHas121Stops() {
        let ladder = OverridePlist.ladder(nativeWidth: 3840, nativeHeight: 2160)
        #expect(ladder.count == 121)
        #expect(ladder.first?.width == 3840 && ladder.first?.height == 2160)
        #expect(ladder.last?.width == 1920 && ladder.last?.height == 1080)
    }

    @Test func ladderCountMatchesLadderWithoutAllocating() {
        let cases: [(Int, Int)] = [(2560, 1440), (3840, 2160), (5120, 2880), (1920, 1080), (1280, 720), (800, 600), (0, 0)]
        for (width, height) in cases {
            #expect(OverridePlist.ladderCount(nativeWidth: width, nativeHeight: height)
                == OverridePlist.ladder(nativeWidth: width, nativeHeight: height).count)
        }
    }

    @Test func encodesBackingSizeAsBigEndianPair() {
        let entry = OverridePlist.encode(backingWidth: 5120, backingHeight: 2880)
        #expect([UInt8](entry) == [0x00, 0x00, 0x14, 0x00, 0x00, 0x00, 0x0B, 0x40])
        let decoded = OverridePlist.decode(entry)
        #expect(decoded?.backingWidth == 5120 && decoded?.backingHeight == 2880)
        // Non-zero startIndex slice and short buffers.
        let padded = Data([0xFF, 0xFE]) + entry + Data([0x01])
        let sliced = OverridePlist.decode(padded[2 ..< 10])
        #expect(sliced?.backingWidth == 5120 && sliced?.backingHeight == 2880)
        #expect(OverridePlist.decode(Data([0, 0, 0, 1])) == nil)
    }

    @Test func scaleResolutionsAreTwiceTheLooksLikeSize() {
        let entries = OverridePlist.scaleResolutions(nativeWidth: 2560, nativeHeight: 1440)
        #expect(entries.count == 81)
        let first = OverridePlist.decode(entries[0])
        #expect(first?.backingWidth == 5120 && first?.backingHeight == 2880)
    }

    @Test func overridePathUsesLowercaseHex() {
        #expect(OverridePlist.path(vendor: 0x469, product: 0x27EC)
            == "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-469/DisplayProductID-27ec")
        #expect(OverridePlist.path(vendor: 0x1E6D, product: 0x5BC1)
            == "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1e6d/DisplayProductID-5bc1")
    }

    @Test func removalRecognizesAppOverridesAndPreservesOtherFiles() throws {
        let ladder = OverridePlist.scaleResolutions(nativeWidth: 2560, nativeHeight: 1440)
        let original: [String: Any] = ["DisplayProductName": "Panel", "scale-resolutions": [ladder[0]]]
        let backup = try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0)
        for marked in [false, true] {
            let standalone = try OverridePlist.makePlist(merging: nil, scaleResolutions: ladder, markOwnership: marked)
            let merged = try OverridePlist.makePlist(merging: original, scaleResolutions: ladder, markOwnership: marked)
            #expect(OverridePlist.managedEntryCount(data: standalone, original: nil) == ladder.count)
            #expect(OverridePlist.managedEntryCount(data: merged, original: backup) == ladder.count)
            #expect(OverridePlist.managedEntryCount(data: merged, original: nil) == 0)
        }
        #expect(OverridePlist.managedEntryCount(data: backup, original: nil) == 0)
        #expect(OverridePlist.managedEntryCount(data: backup, original: backup) == 0)
    }

    @Test func plistRoundTripKeepsOtherKeys() throws {
        let entries = OverridePlist.scaleResolutions(nativeWidth: 2560, nativeHeight: 1440)
        let existing: [String: Any] = ["DisplayProductName": "ROG PG279Q", "scale-resolutions": [Data([0, 0, 0, 1, 0, 0, 0, 1])]]
        let data = try OverridePlist.makePlist(merging: existing, scaleResolutions: entries)
        let plist = OverridePlist.read(data)
        #expect(plist?["DisplayProductName"] as? String == "ROG PG279Q")
        #expect(OverridePlist.scaleResolutions(in: plist) == entries)
    }
}
