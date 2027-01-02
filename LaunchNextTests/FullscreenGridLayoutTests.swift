import XCTest
import CoreGraphics

// The production geometry source is also compiled into this test target.
final class FullscreenGridLayoutTests: XCTestCase {
    private struct SimulatedViewport {
        let gridSize: CGSize
        let top: CGFloat
        let bottom: CGFloat
        let horizontal: CGFloat
    }

    private let defaultColumns = 7
    private let defaultRows = 5
    private let defaultColumnSpacing: CGFloat = 20
    private let defaultRowSpacing: CGFloat = 14
    private let defaultIconScale: CGFloat = 0.95

    // Fractions matching GridConfig in LaunchpadView.swift
    private let fullscreenTopFraction: CGFloat = 0.035
    private let fullscreenBottomFraction: CGFloat = 0.06
    private let fullscreenHorizontalFraction: CGFloat = 0.04

    /// Computes outer geometry matching `launchpadMainContent` with default macOS chrome.
    private func simulatedGridViewport(windowSize: CGSize,
                                       isFullscreen: Bool,
                                       pageCount: Int,
                                       outerWindowPadding: CGFloat = 16,
                                       headerHeight: CGFloat = 52,
                                       postHeaderSpacer: CGFloat = 16,
                                       vStackSpacing: CGFloat = 8,
                                       indicatorTopPadding: CGFloat = 12,
                                       indicatorHeight: CGFloat = 28,
                                       indicatorOffset: CGFloat = 27) -> SimulatedViewport {
        let geoW = windowSize.width - outerWindowPadding * 2
        let geoH = windowSize.height - outerWindowPadding * 2
        let top = isFullscreen ? geoH * fullscreenTopFraction : 0
        let bottom = isFullscreen ? geoH * fullscreenBottomFraction : 0
        let horizontal = isFullscreen ? geoW * fullscreenHorizontalFraction : 0

        let hasIndicator = pageCount > 1
        let childCount = (isFullscreen ? 1 : 0) + 3 + (hasIndicator ? 1 : 0) + (isFullscreen ? 1 : 0)
        let totalVStackSpacing = CGFloat(childCount - 1) * vStackSpacing
        let indicatorTotal = hasIndicator ? (indicatorTopPadding + indicatorHeight + indicatorOffset) : 0

        let gridW = geoW - horizontal * 2
        let gridH = geoH - top - headerHeight - postHeaderSpacer - indicatorTotal - bottom - totalVStackSpacing
        return SimulatedViewport(gridSize: CGSize(width: gridW, height: gridH),
                                 top: top,
                                 bottom: bottom,
                                 horizontal: horizontal)
    }

    private func computeDefault(for viewport: SimulatedViewport) -> GridLayoutMetrics {
        GridLayoutMetrics.compute(
            GridLayoutMetrics.Input(
                gridSize: viewport.gridSize,
                columns: defaultColumns,
                rows: defaultRows,
                columnSpacing: defaultColumnSpacing,
                rowSpacing: defaultRowSpacing,
                iconScale: defaultIconScale,
                outerTopPadding: viewport.top,
                outerBottomPadding: viewport.bottom
            )
        )
    }

    func testFullscreen1728x1117AppliesTopAndBottomPaddingOnce() {
        let viewport = simulatedGridViewport(windowSize: CGSize(width: 1728, height: 1117),
                                             isFullscreen: true,
                                             pageCount: 2)
        let metrics = computeDefault(for: viewport)

        // Inner grid must not re-apply outer fullscreen padding.
        XCTAssertEqual(metrics.innerTopInset, 0, accuracy: 0.001)
        XCTAssertEqual(metrics.innerBottomInset, 0, accuracy: 0.001)
        XCTAssertEqual(metrics.totalTopPadding, viewport.top, accuracy: 0.001)
        XCTAssertEqual(metrics.totalBottomPadding, viewport.bottom, accuracy: 0.001)
        XCTAssertEqual(metrics.availableHeight, viewport.gridSize.height, accuracy: 0.001)

        // Rows must fill the full grid viewport height (no bottom-heavy empty space).
        let totalRowSpacing = defaultRowSpacing * CGFloat(defaultRows - 1)
        let expectedRowHeight = (viewport.gridSize.height - totalRowSpacing) / CGFloat(defaultRows)
        XCTAssertEqual(metrics.rowHeight, expectedRowHeight, accuracy: 0.001)
        XCTAssertEqual(metrics.rowHeight, 150.185, accuracy: 0.01)
        XCTAssertEqual(metrics.rowHeight + defaultRowSpacing, 164.185, accuracy: 0.01)
        XCTAssertEqual(metrics.iconSize, expectedRowHeight * defaultIconScale, accuracy: 0.001)
    }

    func testFullscreen1728x1117SinglePageUsesFullGridHeight() {
        let viewport = simulatedGridViewport(windowSize: CGSize(width: 1728, height: 1117),
                                             isFullscreen: true,
                                             pageCount: 1)
        let metrics = computeDefault(for: viewport)

        XCTAssertEqual(metrics.innerTopInset, 0, accuracy: 0.001)
        XCTAssertEqual(metrics.innerBottomInset, 0, accuracy: 0.001)
        XCTAssertEqual(metrics.availableHeight, viewport.gridSize.height, accuracy: 0.001)

        let totalOccupied = metrics.rowHeight * CGFloat(defaultRows) + defaultRowSpacing * CGFloat(defaultRows - 1)
        XCTAssertEqual(totalOccupied, viewport.gridSize.height, accuracy: 0.001)
    }

    func testFullscreenDisplaysIncludingUltrawideAndNarrowApplyPaddingOnce() {
        let displays = [
            CGSize(width: 1280, height: 1024),
            CGSize(width: 1440, height: 900),
            CGSize(width: 1920, height: 1080),
            CGSize(width: 2560, height: 1440),
            CGSize(width: 3440, height: 1440),
            CGSize(width: 5120, height: 1440)
        ]

        for size in displays {
            let viewport = simulatedGridViewport(windowSize: size, isFullscreen: true, pageCount: 2)
            let metrics = computeDefault(for: viewport)

            XCTAssertEqual(metrics.innerTopInset, 0, accuracy: 0.001, "Top inset duplicated on \(size)")
            XCTAssertEqual(metrics.innerBottomInset, 0, accuracy: 0.001, "Bottom inset duplicated on \(size)")
            XCTAssertEqual(metrics.availableHeight,
                           viewport.gridSize.height,
                           accuracy: 0.001,
                           "Available height shrunk on \(size)")

            let expectedRowHeight = max(56, (viewport.gridSize.height - defaultRowSpacing * 4) / 5)
            XCTAssertEqual(metrics.rowHeight, expectedRowHeight, accuracy: 0.001, "Row height mismatch on \(size)")
            XCTAssertEqual(metrics.iconSize,
                           min(metrics.columnWidth, expectedRowHeight) * defaultIconScale,
                           accuracy: 0.001,
                           "Icon size mismatch on \(size)")
        }
    }

    func testWindowedCompactModeRemainsUnchanged() {
        for size in [CGSize(width: 1024, height: 768), CGSize(width: 800, height: 600)] {
            let viewport = simulatedGridViewport(windowSize: size, isFullscreen: false, pageCount: 2)
            XCTAssertEqual(viewport.top, 0)
            XCTAssertEqual(viewport.bottom, 0)
            XCTAssertEqual(viewport.horizontal, 0)

            let metrics = computeDefault(for: viewport)

            XCTAssertEqual(metrics.totalTopPadding, 0)
            XCTAssertEqual(metrics.totalBottomPadding, 0)
            XCTAssertEqual(metrics.availableHeight, viewport.gridSize.height, accuracy: 0.001)
            let expectedRowHeight = max(56, (viewport.gridSize.height - defaultRowSpacing * 4) / 5)
            XCTAssertEqual(metrics.rowHeight, expectedRowHeight, accuracy: 0.001)
        }
    }

    func testZeroNegativeSizesAndNonPositiveCountsStayBounded() {
        for size in [CGSize.zero, CGSize(width: -400, height: -300)] {
            let metrics = GridLayoutMetrics.compute(
                GridLayoutMetrics.Input(
                    gridSize: size,
                    columns: 0,
                    rows: -3,
                    columnSpacing: defaultColumnSpacing,
                    rowSpacing: defaultRowSpacing,
                    iconScale: defaultIconScale,
                    outerTopPadding: 38,
                    outerBottomPadding: 65
                )
            )
            XCTAssertEqual(metrics.availableWidth, 0)
            XCTAssertEqual(metrics.availableHeight, 0)
            XCTAssertEqual(metrics.innerTopInset, 0)
            XCTAssertEqual(metrics.innerBottomInset, 0)
            XCTAssertEqual(metrics.columnWidth, 40)
            XCTAssertEqual(metrics.rowHeight, 56)
            XCTAssertEqual(metrics.iconSize, 40 * defaultIconScale, accuracy: 0.001)
        }
    }

    func testMinimumDimensionsAndIconScaleClamping() {
        let tiny = GridLayoutMetrics.compute(
            GridLayoutMetrics.Input(
                gridSize: CGSize(width: 120, height: 100),
                columns: 7,
                rows: 5,
                columnSpacing: 20,
                rowSpacing: 14,
                iconScale: 2.0,
                outerTopPadding: 10,
                outerBottomPadding: 20
            )
        )
        XCTAssertEqual(tiny.innerTopInset, 0)
        XCTAssertEqual(tiny.innerBottomInset, 0)
        XCTAssertEqual(tiny.columnWidth, 40)
        XCTAssertEqual(tiny.rowHeight, 56)
        XCTAssertEqual(tiny.iconSize, 40 * 1.15, accuracy: 0.001)

        let smallScale = GridLayoutMetrics.compute(
            GridLayoutMetrics.Input(
                gridSize: CGSize(width: 1560, height: 807),
                columns: 7,
                rows: 5,
                columnSpacing: 20,
                rowSpacing: 14,
                iconScale: 0.2,
                outerTopPadding: 38,
                outerBottomPadding: 65
            )
        )
        XCTAssertEqual(smallScale.iconSize, smallScale.rowHeight * 0.6, accuracy: 0.001)
    }

    func testVerticalCenterSymmetryInsideGridViewport() {
        let viewport = simulatedGridViewport(windowSize: CGSize(width: 1728, height: 1117),
                                             isFullscreen: true,
                                             pageCount: 2)
        let metrics = computeDefault(for: viewport)

        // First row starts at innerTopInset; last row ends at gridSize.height - innerBottomInset.
        let topMargin = metrics.innerTopInset
        let rowStackHeight = metrics.rowHeight * CGFloat(defaultRows) + defaultRowSpacing * CGFloat(defaultRows - 1)
        let bottomMargin = viewport.gridSize.height - (topMargin + rowStackHeight)
        XCTAssertEqual(topMargin, 0, accuracy: 0.001)
        XCTAssertEqual(bottomMargin, 0, accuracy: 0.001)
    }
}
