import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// `icon-check.png`: the icon among neighbours at real size, 1x and 2x, on all menu bars, and
/// `icon-turn.png`: one turn, enlarged and at 2x size, with the dot for an update on one bar.
/// `GLOBE_PREVIEW_DIR=/some/folder swift test --filter writeIconCheck`
@Test(.enabled(if: previewFolder != nil))
func writeIconCheck() throws {
    let folder = URL(filePath: try #require(previewFolder))
    let icon = MenuIconRenderer(mask: try worldMask())
    let bars = MenuBarStyle.all
    let check = try draw(960, bars.count * 90) { context in
        for (row, bar) in bars.enumerated() {
            let y = CGFloat((bars.count - 1 - row) * 90)
            for scale in [1, 2] {
                context.saveGState()
                context.translateBy(x: scale == 1 ? 480 : 0, y: scale == 1 ? y + 60 : y)
                if scale == 1 { context.translateBy(x: -480, y: 0) }
                context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                bar.fill(CGRect(x: 0, y: 0, width: 960 / scale, height: 30), in: context)
                let gap = bar.drawNeighbours(right: 470, middle: 15, in: context)
                let image = try #require(icon.bitmap(MenuIconLook(), scale: scale)?.cgImage)
                context.interpolationQuality = .none
                bar.draw(image, in: CGRect(x: gap - 9, y: 6, width: 18, height: 18), of: context)
                context.restoreGState()
            }
        }
    }
    try save(check, to: folder.appending(path: "icon-check.png"))
    let turn = try draw(12 * 108, 2 * 160) { context in
        context.interpolationQuality = .none
        for (row, bar) in [MenuBarStyle.salmon, MenuBarStyle.green].enumerated() {
            bar.fill(CGRect(x: 0, y: row * 160, width: 12 * 108, height: 160), in: context)
            for step in 0..<12 {
                let look = MenuIconLook(rotation: 2 * .pi * Float(step) / 12, hasDot: row == 1)
                let image = try #require(icon.bitmap(look, scale: 2)?.cgImage)
                bar.draw(image, in: CGRect(x: step * 108, y: row * 160 + 48, width: 108, height: 108), of: context)
                bar.draw(image, in: CGRect(x: step * 108 + 36, y: row * 160 + 6, width: 36, height: 36), of: context)
            }
        }
    }
    try save(turn, to: folder.appending(path: "icon-turn.png"))
}
