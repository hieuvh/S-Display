import CoreGraphics
import Foundation

/// Identity and active image dimensions from an EDID 1.x base block.
struct DisplayEDID {
    let vendor: UInt32
    let product: UInt32
    let serial: UInt32
    let imageSize: CGSize

    init?(_ data: Data) {
        let bytes = Array(data.prefix(128))
        guard bytes.count == 128, bytes.starts(with: [0, 255, 255, 255, 255, 255, 255, 0]),
              bytes[18] == 1, bytes.reduce(UInt8(0), &+) == 0 else { return nil }

        vendor = UInt32(bytes[8]) << 8 | UInt32(bytes[9])
        product = UInt32(bytes[11]) << 8 | UInt32(bytes[10])
        serial = UInt32(bytes[12]) | UInt32(bytes[13]) << 8 | UInt32(bytes[14]) << 16 | UInt32(bytes[15]) << 24

        // The first detailed timing gives millimetres. The base image size only gives centimetres.
        let width = Int(bytes[66]) | Int(bytes[68] & 0xf0) << 4
        let height = Int(bytes[67]) | Int(bytes[68] & 0x0f) << 8
        if (bytes[54] != 0 || bytes[55] != 0), width > 0, height > 0 {
            imageSize = CGSize(width: width, height: height)
        } else if bytes[21] > 0, bytes[22] > 0 {
            imageSize = CGSize(width: Int(bytes[21]) * 10, height: Int(bytes[22]) * 10)
        } else {
            // A single nonzero axis in EDID 1.4 encodes aspect ratio.
            return nil
        }
    }

    static func imageSize(in records: [Self], vendor: UInt32, product: UInt32, serial: UInt32) -> CGSize? {
        let matches = records.filter { $0.vendor == vendor && $0.product == product && (serial == 0 || serial == $0.serial) }
        guard let size = matches.first?.imageSize, matches.allSatisfy({ $0.imageSize == size }) else { return nil }
        return size
    }
}
