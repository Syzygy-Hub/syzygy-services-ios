import SyzygyFoundation

/// A clock that only moves when told to.
struct ManualTimeProvider: TimeProvider {
    private let milliseconds = Locked<Int64>(1_000_000)

    func now() -> SyzygyTimestamp { SyzygyTimestamp(millisecondsSinceEpoch: milliseconds.value) }

    func since(_ timestamp: SyzygyTimestamp) -> SyzygyDuration {
        .milliseconds(now().millisecondsSinceEpoch - timestamp.millisecondsSinceEpoch)
    }

    func advance(by amount: Int64) { milliseconds.mutate { $0 += amount } }
}
