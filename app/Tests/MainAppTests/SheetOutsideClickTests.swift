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
        let result1 = pair.up()
        #expect(!result1)
        let result2 = pair.down(outside: false)
        #expect(!result2)
        let result3 = pair.up()
        #expect(!result3)
        let result4 = pair.down(outside: true)
        #expect(result4)
        #expect(pair.armed)
        let result5 = pair.up()
        #expect(result5)
        #expect(!pair.armed)
        let result6 = pair.up()
        #expect(!result6)
        let result7 = pair.down(outside: true)
        #expect(result7)
        let result8 = pair.down(outside: false)
        #expect(!result8) // Lost/stale mouse-up cannot dismiss a new click.
        let result9 = pair.up()
        #expect(!result9)
    }
}
