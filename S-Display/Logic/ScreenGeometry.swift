import CoreGraphics
import Foundation

enum ScreenGeometry {
    static func validSize(_ size: CGSize) -> CGSize? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return size
    }

    /// Common monitor diagonals offered in the size menu.
    static let presetDiagonals: [Double] = [21.5, 23.8, 24, 27, 28, 31.5, 32, 34, 38, 40, 43]

    /// Width and height in millimetres of a panel with this diagonal and pixel aspect ratio.
    static func physicalSize(diagonalInches: Double, pixelWidth: Int, pixelHeight: Int) -> (width: Double, height: Double) {
        let diagonalPixels = hypot(Double(pixelWidth), Double(pixelHeight))
        let millimetresPerPixel = diagonalInches * 25.4 / diagonalPixels
        return (Double(pixelWidth) * millimetresPerPixel, Double(pixelHeight) * millimetresPerPixel)
    }

    static func diagonalInches(widthMM: Double, heightMM: Double) -> Double {
        (widthMM * widthMM + heightMM * heightMM).squareRoot() / 25.4
    }

    /// Accepts "27", "27.5", "27,5", `27"`, `27″`, `27”`, or `27 inch`; nil unless it is a plausible monitor size.
    static func parseDiagonal(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces)
            .lowercased()
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "″", with: "")
            .replacingOccurrences(of: "”", with: "")
            .replacingOccurrences(of: "“", with: "")
            .replacingOccurrences(of: "inches", with: "")
            .replacingOccurrences(of: "inch", with: "")
            .replacingOccurrences(of: "in", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), (10 ... 100).contains(value) else { return nil }
        return value
    }

    /// `27"`, `31.5"`.
    static func label(_ inches: Double) -> String {
        let rounded = (inches * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))\"" : String(format: "%.1f\"", rounded)
    }
}

enum MenuPanelGeometry {
    static let defaultMaxScrollHeight: CGFloat = 500
    static let topGap: CGFloat = 6
    static let edgeMargin: CGFloat = 8

    static func maxScrollHeight(visibleHeight: CGFloat, chromeHeight: CGFloat, cap: CGFloat = defaultMaxScrollHeight) -> CGFloat {
        let maxPanelHeight = max(0, visibleHeight - topGap - edgeMargin)
        return min(cap, max(0, maxPanelHeight - chromeHeight)).rounded(.down)
    }

    static func frame(anchor: CGRect?, panelSize: CGSize, visibleFrame: CGRect, screenFrame: CGRect? = nil) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return CGRect(origin: .zero, size: panelSize)
        }

        let maxWidth = max(1, visibleFrame.width - edgeMargin * 2)
        let maxHeight = max(1, visibleFrame.height - topGap - edgeMargin)
        let width = min(panelSize.width, maxWidth).rounded(.up)
        let height = min(panelSize.height, maxHeight).rounded(.up)

        let validAnchor: CGRect? = if let anchor, anchor.width > 0, anchor.height > 0 {
            if let screenFrame {
                (anchor.midX >= screenFrame.minX - 4
                    && anchor.midX <= screenFrame.maxX + 4
                    && anchor.maxY >= screenFrame.minY
                    && anchor.minY <= screenFrame.maxY + 4) ? anchor : nil
            } else {
                anchor
            }
        } else {
            nil
        }

        let idealX = validAnchor.map { ($0.midX - width / 2).rounded() } ?? (visibleFrame.maxX - width - edgeMargin)
        let minX = visibleFrame.minX + edgeMargin
        let maxX = max(minX, visibleFrame.maxX - width - edgeMargin)
        let x = min(max(idealX, minX), maxX)

        let topY = (validAnchor.map { min($0.minY, visibleFrame.maxY) } ?? visibleFrame.maxY) - topGap
        let idealY = (topY - height).rounded()
        let minY = visibleFrame.minY + edgeMargin
        let maxY = max(minY, visibleFrame.maxY - height - topGap)
        let y = min(max(idealY, minY), maxY)

        return CGRect(x: x, y: y, width: width, height: height)
    }
}
