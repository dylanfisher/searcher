import Foundation

/// A gate for a stub's blocking calls. Calls pass at once until the test calls `hold()`; from
/// then on each `pass()` blocks until `release()`, as a call to a volume that stopped answering
/// does.
public final class Hold: @unchecked Sendable {
    // `condition` guards everything below it.
    private let condition = NSCondition()
    private var held: Bool
    private var waiting = 0

    /// - Parameter held: whether calls block from the start.
    public init(held: Bool = false) {
        self.held = held
    }

    /// Returns at once, or once `release()` is called while held.
    public func pass() {
        condition.withLock {
            waiting += 1
            while held { condition.wait() }
            waiting -= 1
        }
    }

    /// Holds every call made from now on until `release()`.
    public func hold() {
        condition.withLock { held = true }
    }

    /// Lets every held call, and every later one, go ahead.
    public func release() {
        condition.withLock {
            held = false
            condition.broadcast()
        }
    }

    /// Calls blocked in `pass()` now.
    public var heldCalls: Int { condition.withLock { held ? waiting : 0 } }
}
