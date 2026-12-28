import Foundation
import Testing
@testable import MainApp

struct SheetOutsideClickTests {
    private let parent = CGRect(x: 0, y: 0, width: 900, height: 700)
    private let sheet = CGRect(x: 200, y: 150, width: 500, height: 400)

    @Test func onlyClicksOutsideTheAttachedSheetInItsOwnParentQualify() {
        let outside = CGPoint(x: 100, y: 100)
        let inside = CGPoint(x: 450, y: 300)
        let anotherDisplay = CGPoint(x: 1100, y: 700)
        func qualifies(_ point: CGPoint, front: Bool = true, own: Bool = true) -> Bool {
            SheetOutsideClick.shouldDismiss(point: point, parentFrame: parent, sheetFrame: sheet,
                                            isAttachedFrontmost: front, isOwnWindow: own)
        }
        #expect(qualifies(outside))
        #expect(!qualifies(inside))
        #expect(!qualifies(anotherDisplay))
        #expect(!qualifies(outside, front: false))
        #expect(!qualifies(outside, own: false))
    }

    @Test func clickPairConsumesBothHalvesAndResetIsOneShot() {
        var pair = SheetOutsideClick.ClickPair()
        #expect(!pair.up())
        #expect(!pair.down(outside: false))
        #expect(!pair.up())
        #expect(pair.down(outside: true))
        #expect(pair.armed)
        #expect(pair.up())
        #expect(!pair.armed)
        #expect(!pair.up())
        #expect(pair.down(outside: true))
        #expect(!pair.down(outside: false)) // Lost/stale mouse-up cannot dismiss a new click.
        #expect(!pair.up())
    }
}
