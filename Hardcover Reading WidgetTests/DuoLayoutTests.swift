import Foundation
import Testing
@testable import Softcover

struct DuoLayoutTests {
    @Test(arguments: [
        CGRect(x: 0, y: 0, width: 244, height: 180),
        CGRect(x: 16, y: 12, width: 480, height: 280),
        CGRect(x: 32, y: 20, width: 720, height: 900),
        CGRect(x: 70, y: 0, width: 960, height: 600),
        CGRect(x: 0, y: 0, width: 0, height: 0)
    ])
    func scanTargetStaysWithinCurrentSafeArea(_ bounds: CGRect) {
        let target = ScannerLayout.scanArea(in: bounds, divisions: [])
        #expect(target.minX >= bounds.minX && target.maxX <= bounds.maxX)
        #expect(target.minY >= bounds.minY && target.maxY <= bounds.maxY)
        #expect(target.width <= 300 && target.height <= 160)
    }

    @Test(arguments: [
        CGRect(x: 390, y: 0, width: 20, height: 900),
        CGRect(x: 0, y: 440, width: 800, height: 20),
        CGRect(x: 100, y: 0, width: 40, height: 900),
        CGRect(x: 0, y: 200, width: 800, height: 35)
    ])
    func scanTargetAndInstructionsAvoidEitherHingeAxis(_ hinge: CGRect) {
        let bounds = CGRect(x: 24, y: 16, width: 740, height: 860)
        let panel = ScannerLayout.usableRegion(in: bounds, divisions: [hinge])
        let target = ScannerLayout.scanArea(in: panel, divisions: [])
        #expect(bounds.contains(panel))
        #expect(!panel.intersects(hinge) || panel.intersection(hinge).isEmpty)
        #expect(!target.intersects(hinge))
        #expect(panel.contains(target))
    }

    @Test func inactiveOrExternalHingeDoesNotChangeLayout() {
        let bounds = CGRect(x: 70, y: 18, width: 320, height: 210)
        #expect(ScannerLayout.scanArea(in: bounds, divisions: []) ==
                ScannerLayout.scanArea(in: bounds, divisions: [CGRect(x: 900, y: 0, width: 20, height: 1000)]))
    }
}
