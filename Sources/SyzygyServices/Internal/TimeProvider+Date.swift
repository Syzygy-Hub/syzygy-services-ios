import Foundation
import SyzygyFoundation

extension TimeProvider {
    /// `now()` as a `Date`, for the public API that uses `Date`.
    func date() -> Date {
        Date(timeIntervalSince1970: Double(now().millisecondsSinceEpoch) / 1000)
    }
}
