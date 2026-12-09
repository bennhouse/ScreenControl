import Foundation

/// `ScreenControl --selftest-ddcgate`: the DDC gate's decisions, with a made-up clock and a
/// throwaway defaults domain (no hardware access).
enum DDCGateSelfTest {
    static func run() -> Bool {
        let suite = "ScreenControl.ddcgate.selftest"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.4, forKey: "ddc.monitor.last") // answered in an earlier version
        var ok = true
        func check(_ condition: Bool, _ label: String) {
            print("\(condition ? "ok  " : "FAIL") \(label)")
            ok = ok && condition
        }
        let t0 = Date()
        var gate = DDCGate(defaults: defaults)

        check(gate.decide("monitor", quietFor: 0) == .ask, "known monitor is asked at once")
        check(gate.mayRetry("monitor"), "known monitor gets retries")
        check(gate.decide("tv", quietFor: 0.8) == .later(DDCGate.quietPeriod - 0.8), "new display waits for a quiet configuration")
        check(!gate.mayRetry("tv"), "new display gets no retries or panel look")
        check(gate.decide("tv", quietFor: 3) == .ask, "new display asked once quiet")
        gate.noteAsked("tv", at: t0)
        check(gate.decide("tv", quietFor: 10) == .never, "one round per connection")
        check(gate.noteRemoved("tv", at: t0.addingTimeInterval(1.2)), "drop right after the request blocks it")
        check(gate.decide("tv", quietFor: 10) == .never, "blocked after reconnecting")
        check(DDCGate(defaults: defaults).isUnsafe("tv"), "block is saved")

        // Unplugged long after its round: a new round on the next connection, not blocked.
        gate.noteAsked("other", at: t0)
        check(!gate.noteRemoved("other", at: t0.addingTimeInterval(60)), "late removal does not block")
        check(gate.decide("other", quietFor: 5) == .ask, "new round after reconnecting")

        // A known monitor is never blocked.
        gate.noteAsked("monitor", at: t0)
        check(!gate.noteRemoved("monitor", at: t0.addingTimeInterval(0.5)), "answering monitor never blocked")

        // A display that answers is remembered and unblocked.
        gate.noteAsked("slow", at: t0)
        gate.noteAnswered("slow")
        check(DDCGate(defaults: defaults).mayRetry("slow"), "answer is saved")
        check(!gate.noteRemoved("slow", at: t0.addingTimeInterval(0.5)), "display that answered is not blocked")
        print(ok ? "DDC gate: all passed" : "DDC gate: FAILED")
        return ok
    }
}
