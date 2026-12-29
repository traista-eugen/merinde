/// Numbers the times something is read. Two can be on their way at once, and the answer to the earlier one may come
/// last: it must not replace what is newer.
struct LoadOrder {
    private var last = 0
    private var shown = 0

    /// Before asking.
    mutating func next() -> Int {
        last += 1
        return last
    }

    /// Something asked for later is on screen already.
    func isOld(_ number: Int) -> Bool { number < shown }
    /// This answer is the one on screen.
    func isShown(_ number: Int) -> Bool { number == shown }
    mutating func show(_ number: Int) { shown = max(shown, number) }
}
