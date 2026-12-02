import Foundation

/// Caps concurrent expensive utility work (content search, duplicate scans, folder-size walks).
final class UtilityWorkLimiter {
    static let shared = UtilityWorkLimiter(maxConcurrent: 4)

    private let slots: DispatchSemaphore
    private let queue = DispatchQueue(
        label: "com.dirscope.utility-work",
        qos: .utility,
        attributes: .concurrent
    )

    init(maxConcurrent: Int) {
        slots = DispatchSemaphore(value: max(1, maxConcurrent))
    }

    func perform<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                self.slots.wait()
                let value = work()
                self.slots.signal()
                continuation.resume(returning: value)
            }
        }
    }
}