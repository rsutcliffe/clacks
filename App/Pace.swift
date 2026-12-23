/// Decides when the Standard route is too slow to be pleasant: the link is busy nearly all the time and still
/// delivers few pictures, for several seconds running.
struct Pace {
    private var slow = 0

    /// Called once a second. True once, when the run of slow seconds is long enough.
    mutating func add(updates: Int, busy: Double, seconds: Double) -> Bool {
        slow = busy > seconds * 0.7 && Double(updates) < seconds * 12 ? slow + 1 : 0
        return slow == 3
    }
}
