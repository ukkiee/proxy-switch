import Foundation

extension String {
    /// "==" takes a composed and a decomposed syllable as one. What a person
    /// typed is saved and sent by its bytes, so it is compared by them.
    public func sameBytes(as other: String) -> Bool {
        // Two copies of one text share their storage, and the rest is one memcmp.
        let quick = utf8.withContiguousStorageIfAvailable { mine in
            other.utf8.withContiguousStorageIfAvailable { theirs in
                guard mine.count == theirs.count else { return false }
                guard let a = mine.baseAddress, let b = theirs.baseAddress, a != b else { return true }
                return memcmp(a, b, mine.count) == 0
            }
        }
        if case .some(.some(let same)) = quick { return same }
        return utf8.count == other.utf8.count && utf8.elementsEqual(other.utf8)
    }
}
