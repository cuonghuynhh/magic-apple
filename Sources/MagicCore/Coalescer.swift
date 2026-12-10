import Foundation

/// Lock-based latest-value mailbox: `put` overwrites, `take` drains.
public final class Coalescer<T> {
    private var value: T?
    private var lock = os_unfair_lock()

    public init() {}

    public func put(_ v: T) {
        os_unfair_lock_lock(&lock)
        value = v
        os_unfair_lock_unlock(&lock)
    }

    public func take() -> T? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        defer { value = nil }
        return value
    }
}
