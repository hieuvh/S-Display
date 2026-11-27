import Foundation
import Testing

struct ScreenGeometryTests {
    @Test func a27Inch4KPanelIs163PPI() {
        let size = ScreenGeometry.physicalSize(diagonalInches: 27, pixelWidth: 3840, pixelHeight: 2160)
        #expect(abs(size.width - 597.7) < 0.5)
        #expect(abs(size.height - 336.2) < 0.5)
        #expect(Int((3840 / (size.width / 25.4)).rounded()) == 163)
        #expect(abs(ScreenGeometry.diagonalInches(widthMM: size.width, heightMM: size.height) - 27) < 0.001)
    }

    @Test func parsesTypedDiagonals() {
        #expect(ScreenGeometry.parseDiagonal("27") == 27)
        #expect(ScreenGeometry.parseDiagonal(" 31,5 ") == 31.5)
        #expect(ScreenGeometry.parseDiagonal("27\"") == 27)
        #expect(ScreenGeometry.parseDiagonal("27″") == 27)
        #expect(ScreenGeometry.parseDiagonal("27”") == 27)
        #expect(ScreenGeometry.parseDiagonal("27 inch") == 27)
        #expect(ScreenGeometry.parseDiagonal("27 INCH") == 27)
        #expect(ScreenGeometry.parseDiagonal("27 IN") == 27)
        #expect(ScreenGeometry.parseDiagonal("abc") == nil)
        #expect(ScreenGeometry.parseDiagonal("5") == nil)
    }

    @Test func labelsDropTrailingZero() {
        #expect(ScreenGeometry.label(27) == "27\"")
        #expect(ScreenGeometry.label(31.5) == "31.5\"")
        #expect(ScreenGeometry.label(31.75) == "31.8\"")
    }

    @Test func balancedSizeFor27Inch4KReducesPixelCostWithinComfortRange() {
        let size = ScreenGeometry.physicalSize(diagonalInches: 27, pixelWidth: 3840, pixelHeight: 2160)
        let widths = [1920, 2048, 2304, 2560, 3008, 3200, 3360, 3840]
        let stops = widths.map { ModeStop(mode: RawMode(width: $0, height: $0 * 9 / 16, pixelWidth: $0 * 2, pixelHeight: $0 * 9 / 8,
                                                        refreshRate: 60, usableForDesktop: true, source: .coreGraphics(ioModeID: 1))) }
        let pick = ModeLadder.recommendedMode(stops: stops, modes: stops.map(\.mode), native: (3840, 2160),
                                              physicalWidthMM: size.width, defaultMode: nil, currentHz: 60)
        #expect(pick?.width == 2304)
        #expect(pick?.pixelWidth == 4608)
        let smallerPanel = ScreenGeometry.physicalSize(diagonalInches: 21.5, pixelWidth: 3840, pixelHeight: 2160)
        let smallerPick = ModeLadder.recommendedMode(stops: stops, modes: stops.map(\.mode), native: (3840, 2160),
                                                     physicalWidthMM: smallerPanel.width, defaultMode: nil, currentHz: 60)
        #expect(smallerPick?.width == 1920)
    }

    @Test func menuPanelMaxScrollHeightClampsForLowResolution() {
        #expect(MenuPanelGeometry.maxScrollHeight(visibleHeight: 1000, chromeHeight: 220) == 500)
        #expect(MenuPanelGeometry.maxScrollHeight(visibleHeight: 720, chromeHeight: 220) == 486)
        #expect(MenuPanelGeometry.maxScrollHeight(visibleHeight: 500, chromeHeight: 220) == 266)
        #expect(MenuPanelGeometry.maxScrollHeight(visibleHeight: 200, chromeHeight: 220) == 0)
    }

    @Test func menuPanelFrameCentersBelowStatusBarAnchor() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        let anchor = CGRect(x: 1500, y: 1055, width: 30, height: 25)

        let frame = MenuPanelGeometry.frame(
            anchor: anchor,
            panelSize: CGSize(width: 420, height: 360),
            visibleFrame: visible,
            screenFrame: screen
        )

        #expect(frame == CGRect(x: 1305, y: 689, width: 420, height: 360))
    }

    @Test func menuPanelFrameClampsToLeftAndRightEdges() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)

        let rightAnchor = CGRect(x: 1400, y: 875, width: 30, height: 25)
        let rightFrame = MenuPanelGeometry.frame(
            anchor: rightAnchor,
            panelSize: CGSize(width: 420, height: 300),
            visibleFrame: visible,
            screenFrame: screen
        )
        #expect(rightFrame.maxX == visible.maxX - MenuPanelGeometry.edgeMargin)

        let leftAnchor = CGRect(x: 10, y: 875, width: 30, height: 25)
        let leftFrame = MenuPanelGeometry.frame(
            anchor: leftAnchor,
            panelSize: CGSize(width: 420, height: 300),
            visibleFrame: visible,
            screenFrame: screen
        )
        #expect(leftFrame.minX == visible.minX + MenuPanelGeometry.edgeMargin)
    }

    @Test func menuPanelFrameClampsHeightOnLowResolutionDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let visible = CGRect(x: 0, y: 0, width: 1280, height: 695)
        let anchor = CGRect(x: 900, y: 695, width: 30, height: 25)

        let frame = MenuPanelGeometry.frame(
            anchor: anchor,
            panelSize: CGSize(width: 420, height: 800),
            visibleFrame: visible,
            screenFrame: screen
        )

        #expect(frame.height == 695 - MenuPanelGeometry.topGap - MenuPanelGeometry.edgeMargin)
        #expect(frame.minY >= visible.minY + MenuPanelGeometry.edgeMargin)
        #expect(frame.maxY <= visible.maxY - MenuPanelGeometry.topGap)
    }

    @Test func menuPanelFrameHandlesAutoHiddenAndNotchMenuBar() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let autoHiddenVisible = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let autoHiddenAnchor = CGRect(x: 1200, y: 958, width: 30, height: 24)
        let autoHiddenFrame = MenuPanelGeometry.frame(
            anchor: autoHiddenAnchor,
            panelSize: CGSize(width: 420, height: 300),
            visibleFrame: autoHiddenVisible,
            screenFrame: screen
        )
        #expect(autoHiddenFrame.maxY == autoHiddenAnchor.minY - MenuPanelGeometry.topGap)

        let notchVisible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let notchAnchor = CGRect(x: 1200, y: 949, width: 30, height: 33)
        let notchFrame = MenuPanelGeometry.frame(
            anchor: notchAnchor,
            panelSize: CGSize(width: 420, height: 300),
            visibleFrame: notchVisible,
            screenFrame: screen
        )
        #expect(notchFrame.maxY == notchVisible.maxY - MenuPanelGeometry.topGap)
    }

    @Test func menuPanelFrameSupportsNegativeMultiDisplayCoordinatesAndFallback() {
        let leftScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let leftVisible = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let leftAnchor = CGRect(x: -400, y: 1055, width: 30, height: 25)

        let frame = MenuPanelGeometry.frame(
            anchor: leftAnchor,
            panelSize: CGSize(width: 420, height: 300),
            visibleFrame: leftVisible,
            screenFrame: leftScreen
        )
        #expect(frame == CGRect(x: -595, y: 749, width: 420, height: 300))

        let offScreenAnchor = CGRect(x: 500, y: 1055, width: 30, height: 25)
        let fallback = MenuPanelGeometry.frame(
            anchor: offScreenAnchor,
            panelSize: CGSize(width: 420, height: 300),
            visibleFrame: leftVisible,
            screenFrame: leftScreen
        )
        #expect(fallback.maxX == leftVisible.maxX - MenuPanelGeometry.edgeMargin)
        #expect(fallback.maxY == leftVisible.maxY - MenuPanelGeometry.topGap)
    }
}
