import Dispatch
import Foundation

@MainActor
public final class MainActorHeartbeat {
    private static let interval = 5
    private var longest: Duration?
    public private(set) var longestProbeAt: ContinuousClock.Instant?
    private let timer: any DispatchSourceTimer

    public init() {
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: .milliseconds(Self.interval), leeway: .milliseconds(1))
        timer.setEventHandler { @Sendable [weak self] in
            // Timestamp work before it joins the main queue so delays in
            // delivering the timer itself do not count as a main-thread pause.
            let queued = ContinuousClock.now
            DispatchQueue.main.async { [weak self] in
                self?.record(probeAt: queued)
            }
        }
        timer.resume()
    }

    public func stop() async -> Duration? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            timer.setCancelHandler { @Sendable in
                DispatchQueue.main.async { continuation.resume() }
            }
            timer.cancel()
        }
        // A pause can begin up to one sampling interval before the first
        // waiting probe.
        return longest.map { $0 + .milliseconds(Self.interval) }
    }

    private func record(probeAt: ContinuousClock.Instant) {
        let delay = probeAt.duration(to: .now)
        if delay > (longest ?? .zero) {
            longest = delay
            longestProbeAt = probeAt
        }
    }

    deinit { timer.cancel() }
}
