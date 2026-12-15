import Foundation

/// One rule row being dragged by its handle to a new place in the list.
public struct RuleDrag: Equatable, Sendable {
    public let id: String
    /// The row's index when the drag began.
    public let start: Int
    /// How far the pointer has gone down (up is negative).
    public var travel: CGFloat = 0

    public init(id: String, start: Int) {
        self.id = id
        self.start = start
    }

    /// The index the row would land on if let go now.
    public func target(rowHeight: CGFloat, rows: Int) -> Int {
        guard rows > 0, rowHeight > 0 else { return start }
        return min(max(start + Int((travel / rowHeight).rounded()), 0), rows - 1)
    }

    /// How far the row at `index` is drawn from its own place: the dragged
    /// row follows the pointer within the list, and the rows it passes step
    /// one place aside.
    public func offset(of index: Int, rowHeight: CGFloat, rows: Int) -> CGFloat {
        if index == start {
            return min(max(travel, -CGFloat(start) * rowHeight), CGFloat(rows - 1 - start) * rowHeight)
        }
        let target = target(rowHeight: rowHeight, rows: rows)
        if start < target, (start + 1...target).contains(index) { return -rowHeight }
        if target < start, (target..<start).contains(index) { return rowHeight }
        return 0
    }
}
