import CoreGraphics
import Foundation
import Testing

struct DisplayEDIDTests {
    private func baseBlock(serial: UInt8 = 7, width: Int = 697, height: Int = 392,
                           timing: Bool = true, baseHeight: UInt8 = 40) -> Data {
        var bytes = [UInt8](repeating: 0, count: 128)
        bytes[0..<12] = [0, 255, 255, 255, 255, 255, 255, 0, 0x1e, 0x6d, 0xc1, 0x5b]
        bytes[12] = serial
        bytes[18] = 1
        bytes[21] = 70
        bytes[22] = baseHeight
        bytes[54] = timing ? 8 : 0
        bytes[66] = UInt8(truncatingIfNeeded: width)
        bytes[67] = UInt8(truncatingIfNeeded: height)
        bytes[68] = UInt8((width >> 8) << 4 | (height >> 8))
        bytes[127] = 0 &- bytes.reduce(0, &+)
        return Data(bytes)
    }

    @Test func detailedTimingUsesMillimetresBeforeRoundedCentimetres() {
        let data = baseBlock()
        #expect(DisplayEDID(data)?.imageSize == CGSize(width: 697, height: 392))
        #expect(DisplayEDID(baseBlock(timing: false))?.imageSize == CGSize(width: 700, height: 400))
        #expect(DisplayEDID(baseBlock(width: 0))?.imageSize == CGSize(width: 700, height: 400))
        #expect(DisplayEDID(baseBlock(timing: false, baseHeight: 0)) == nil)
        #expect(DisplayEDID(data.dropLast()) == nil)
        var corrupt = data
        corrupt[67] ^= 1
        #expect(DisplayEDID(corrupt) == nil)
    }

    @Test func matchesTheConnectedPanelAndRejectsAmbiguousIdentity() {
        let records = [baseBlock(), baseBlock(serial: 8, width: 355, height: 200)].compactMap(DisplayEDID.init)
        #expect(DisplayEDID.imageSize(in: records, vendor: 0x1e6d, product: 0x5bc1, serial: 8) == CGSize(width: 355, height: 200))
        #expect(DisplayEDID.imageSize(in: records, vendor: 0x1e6d, product: 0x5bc1, serial: 0) == nil)
        #expect(DisplayEDID.imageSize(in: records, vendor: 1, product: 0x5bc1, serial: 8) == nil)
    }
}
