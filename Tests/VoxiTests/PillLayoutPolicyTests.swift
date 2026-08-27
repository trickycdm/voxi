import Foundation
import Testing
@testable import Voxi

struct PillLayoutPolicyTests {
    private let size = CGSize(width: 200, height: 40)
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    private func origin(visibleMinY: CGFloat, screen: CGRect? = nil) -> CGPoint {
        let s = screen ?? self.screen
        let visible = CGRect(x: s.minX, y: visibleMinY, width: s.width, height: s.maxY - 25 - visibleMinY)
        return PillLayoutPolicy.bottomCenterOrigin(size: size, screenFrame: s, visibleFrame: visible)
    }

    @Test func dockVisibleSitsPaddingAboveVisibleFrame() {
        #expect(origin(visibleMinY: 80).y == 104)
    }

    @Test func dockHiddenClampsToMinimumInset() {
        #expect(origin(visibleMinY: 0).y == 96)
        #expect(origin(visibleMinY: 4).y == 96)
    }

    @Test func largeDockWinsOverClamp() {
        #expect(origin(visibleMinY: 150).y == 174)
    }

    @Test func secondaryDisplayInsetIsRelativeToItsOwnFrame() {
        let below = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        #expect(origin(visibleMinY: -1080, screen: below).y == -984)
        #expect(origin(visibleMinY: -1000, screen: below).y == -976)
    }

    @Test func horizontallyCentredOnVisibleFrame() {
        #expect(origin(visibleMinY: 0).x == 860)
    }
}
