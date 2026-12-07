import XCTest
import AppKit

/// Pixel checks of an open pop-up menu, for when the accessibility tree does
/// not list it (ToolbarMoreMenuUITests; main run 47684163335: the screenshot
/// showed the menu open with an icon on every row, yet no poll listed it).
/// Pure functions on a bitmap: no app, no screen.
enum MenuInk {
    private static func luma(_ cg: CGImage) -> [Int]? {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return (0..<(w * h)).map { (Int(pixels[$0 * 4]) * 3 + Int(pixels[$0 * 4 + 1]) * 6 + Int(pixels[$0 * 4 + 2])) / 10 }
    }

    /// Each run of ink across `cg`, in points from its left edge. A column has
    /// ink when its middle rows are not one flat colour (a glyph or a letter;
    /// a highlight or a plain background is flat); marks closer than `gap`
    /// are one run, as the letters of a word.
    static func runs(_ cg: CGImage, scale: CGFloat, gap: CGFloat = 2.5) -> [ClosedRange<CGFloat>] {
        let w = cg.width, h = cg.height
        guard h > 3, let luma = luma(cg) else { return [] }
        let rows = (h / 4)..<(h - h / 4)
        let inked: [Bool] = (0..<w).map { x in
            let column = rows.map { luma[$0 * w + x] }
            return column.max()! - column.min()! > 70
        }
        let maxGap = max(Int(gap * scale), 1)
        var runs: [ClosedRange<CGFloat>] = []
        var x = 0
        while x < w {
            guard inked[x] else { x += 1; continue }
            var end = x
            var probe = x + 1
            while probe < w, probe - end <= maxGap {
                if inked[probe] { end = probe }
                probe += 1
            }
            runs.append(CGFloat(x) / scale...CGFloat(end + 1) / scale)
            x = probe
        }
        // A mark on the left edge is the menu's border, not a glyph: the first
        // item's frame takes in the menu's rounded top corner, and on some
        // runners that edge was inked at x = 0, so "Open" read as that edge,
        // then its icon as the title (main, run 47454361930: marks at 0, 17,
        // 36; the other items at 17, 36).
        return runs.filter { $0.lowerBound >= 2 }
    }

    /// The runs of each text row of a menu's picture: a row is a band of
    /// pixel lines with ink (glyph or letters), bands closer than 3 pt are
    /// one. A separator is too faint to count.
    static func rows(_ cg: CGImage, scale: CGFloat) -> [[ClosedRange<CGFloat>]] {
        guard let luma = luma(cg) else { return [] }
        let w = cg.width
        let inked: [Bool] = (0..<cg.height).map { y in
            let line = luma[(y * w)..<((y + 1) * w)]
            return line.max()! - line.min()! > 70
        }
        let maxGap = Int(3 * scale)
        var bands: [Range<Int>] = []
        var y = 0
        while y < inked.count {
            guard inked[y] else { y += 1; continue }
            var end = y
            var probe = y + 1
            while probe < inked.count, probe - end <= maxGap {
                if inked[probe] { end = probe }
                probe += 1
            }
            if CGFloat(end + 1 - y) >= 4 * scale { bands.append(y..<(end + 1)) }
            y = probe
        }
        return bands.compactMap { band in
            cg.cropping(to: CGRect(x: 0, y: band.lowerBound, width: w, height: band.count))
                .map { runs($0, scale: scale) }
        }
    }

    /// What is wrong with menu rows (label, runs), empty when each row has
    /// an icon then its title, and every title starts in one column after the
    /// icons. `minRows` rows at least: fewer is no menu.
    static func problems(_ rows: [(label: String, runs: [ClosedRange<CGFloat>])], minRows: Int) -> [String] {
        var problems: [String] = []
        var titleStarts: [String: CGFloat] = [:]
        for (label, all) in rows {
            let runs = all.filter { $0.lowerBound >= 4 }
            guard runs.count >= 2 else {
                problems.append("\(label): an icon, then the title; marks at \(runs)")
                continue
            }
            if runs[0].upperBound - runs[0].lowerBound > 24 {
                problems.append("\(label): the first mark is a glyph; marks at \(runs)")
            }
            titleStarts[label] = runs[1].lowerBound
        }
        if let low = titleStarts.values.min(), let high = titleStarts.values.max(), high - low > 2 {
            problems.append("every title starts after the icon column: \(titleStarts)")
        }
        if rows.count < minRows { problems.append("\(rows.count) rows, \(minRows) wanted") }
        return problems
    }
}

/// Checks `MenuInk` on drawn menus (no app launched).
final class MenuInkUITests: XCTestCase {
    /// A menu picture: `count` rows 24 pt apart; each has an icon mark at 14
    /// pt unless in `bare`, and a title of three words from 34 pt (14 in `bare`).
    private func menu(count: Int, bare: Set<Int> = [], scale: CGFloat) -> CGImage {
        let w = Int(180 * scale), h = Int((CGFloat(count) * 24 + 12) * scale)
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // A mark is black with a white line across: the columns are not flat.
        func mark(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: x * scale, y: y * scale, width: width * scale, height: 12 * scale))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: x * scale, y: (y + 5) * scale, width: width * scale, height: 2 * scale))
        }
        for row in 0..<count {
            let y = CGFloat(row) * 24 + 12
            let start: CGFloat = bare.contains(row) ? 14 : 34
            if !bare.contains(row) { mark(14, y, 12) }
            mark(start, y, 20)
            mark(start + 24, y, 8)
            mark(start + 36, y, 40)
        }
        return context.makeImage()!
    }

    func testRowsWithAnIconAndAlignedTitlesPass() {
        for scale: CGFloat in [1, 2] {
            let rows = MenuInk.rows(menu(count: 8, scale: scale), scale: scale)
            XCTAssertEqual(rows.count, 8, "scale \(scale)")
            XCTAssertEqual(MenuInk.problems(rows.enumerated().map { ("row \($0.offset)", $0.element) }, minRows: 6), [], "scale \(scale)")
        }
    }

    func testARowWithoutAnIconIsReported() {
        let rows = MenuInk.rows(menu(count: 8, bare: [3], scale: 2), scale: 2)
        let problems = MenuInk.problems(rows.enumerated().map { ("row \($0.offset)", $0.element) }, minRows: 6)
        XCTAssertTrue(problems.contains { $0.hasPrefix("every title starts") }, "\(problems)")
    }

    func testTooFewRowsIsNoMenu() {
        XCTAssertEqual(MenuInk.problems(MenuInk.rows(menu(count: 3, scale: 1), scale: 1).enumerated().map { ("row \($0.offset)", $0.element) },
                                        minRows: 6), ["3 rows, 6 wanted"])
        XCTAssertEqual(MenuInk.rows(menu(count: 0, scale: 1), scale: 1).count, 0)
    }
}
