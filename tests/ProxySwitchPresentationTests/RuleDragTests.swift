import Foundation
import ProxySwitchPresentation
import Testing

@Suite struct RuleDragTests {
    @Test func theRowLandsOnTheNearestPlaceInsideTheList() {
        var drag = RuleDrag(id: "b", start: 1)
        #expect(drag.target(rowHeight: 40, rows: 4) == 1)
        drag.travel = 19
        #expect(drag.target(rowHeight: 40, rows: 4) == 1)
        drag.travel = 21
        #expect(drag.target(rowHeight: 40, rows: 4) == 2)
        drag.travel = 500
        #expect(drag.target(rowHeight: 40, rows: 4) == 3)
        drag.travel = -500
        #expect(drag.target(rowHeight: 40, rows: 4) == 0)
    }

    @Test func passedRowsStepAsideAndTheDraggedRowStaysInTheList() {
        var down = RuleDrag(id: "a", start: 0)
        down.travel = 85
        #expect((0..<4).map { down.offset(of: $0, rowHeight: 40, rows: 4) } == [85, -40, -40, 0])
        down.travel = 500
        #expect(down.offset(of: 0, rowHeight: 40, rows: 4) == 120)

        var up = RuleDrag(id: "d", start: 3)
        up.travel = -45
        #expect((0..<4).map { up.offset(of: $0, rowHeight: 40, rows: 4) } == [0, 0, 40, -45])
        up.travel = -500
        #expect(up.offset(of: 3, rowHeight: 40, rows: 4) == -120)
    }
}
