import Foundation

/// Decides when an external display may be asked over DDC.
///
/// Some displays drop their link when they are sent DDC traffic they don't understand (a
/// Samsung TV on a USB-C to HDMI adapter is one). macOS then removes the display and adds it
/// again, the reconfiguration starts a new probe, and the display goes on and off in a loop.
/// So a display that has never answered DDC:
/// - is asked only once the configuration has been quiet for `quietPeriod`;
/// - gets one round of reads per connection: no retries, nothing when the panel opens;
/// - is never asked again (on any connection) if it drops off within `dropWindow` of being
///   asked. Nothing is lost: it had no brightness slider anyway.
///
/// Displays that have answered once keep the old behaviour (retries for a monitor still waking
/// up, a new look when the panel opens). Keys are vendor-model-serial, as display IDs can change
/// on reconnect. To ask a blocked display again:
/// `defaults delete local.screencontrol.ScreenControl ddc.<key>.unsafe`.
struct DDCGate {
    static let quietPeriod: TimeInterval = 3
    static let dropWindow: TimeInterval = 6

    private let defaults: UserDefaults?
    private(set) var answered: Set<String> = []
    private(set) var unsafe: Set<String> = []
    /// When a never-answered display was last asked.
    private var askedAt: [String: Date] = [:]
    /// Never-answered displays whose round has run on this connection.
    private var roundDone: Set<String> = []

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let defaults else { return }
        for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix("ddc.") {
            if name.hasSuffix(".answered") || name.hasSuffix(".last") {
                // `.last` is only written after a successful brightness write: it answered.
                answered.insert(String(name.dropFirst(4).dropLast(name.hasSuffix(".last") ? 5 : 9)))
            } else if name.hasSuffix(".unsafe"), (value as? Bool) == true {
                unsafe.insert(String(name.dropFirst(4).dropLast(7)))
            }
        }
    }

    func hasAnswered(_ key: String) -> Bool { answered.contains(key) }
    func isUnsafe(_ key: String) -> Bool { unsafe.contains(key) && !answered.contains(key) }

    /// May the display be asked now? `quietFor`: time since the last display reconfiguration.
    /// `.later(t)`: ask again in `t` seconds.
    enum Decision: Equatable { case ask, later(TimeInterval), never }

    func decide(_ key: String, quietFor: TimeInterval) -> Decision {
        if answered.contains(key) { return .ask }
        if unsafe.contains(key) || roundDone.contains(key) { return .never }
        if quietFor < Self.quietPeriod { return .later(Self.quietPeriod - quietFor) }
        return .ask
    }

    /// Retries and the look when the panel opens: only for displays known to answer.
    func mayRetry(_ key: String) -> Bool { answered.contains(key) }

    mutating func noteAsked(_ key: String, at date: Date) {
        guard !answered.contains(key) else { return }
        askedAt[key] = date
        roundDone.insert(key)
    }

    mutating func noteAnswered(_ key: String) {
        askedAt[key] = nil
        guard !answered.contains(key) else { return }
        answered.insert(key)
        unsafe.remove(key)
        defaults?.set(true, forKey: "ddc.\(key).answered")
        defaults?.removeObject(forKey: "ddc.\(key).unsafe")
    }

    /// The display left the configuration. Returns true when it is newly blocked: it had never
    /// answered and was asked a moment before.
    @discardableResult
    mutating func noteRemoved(_ key: String, at date: Date) -> Bool {
        defer { roundDone.remove(key) } // a new connection gets a new round
        guard !answered.contains(key), !unsafe.contains(key), let asked = askedAt.removeValue(forKey: key),
              date.timeIntervalSince(asked) < Self.dropWindow else { return false }
        unsafe.insert(key)
        defaults?.set(true, forKey: "ddc.\(key).unsafe")
        return true
    }
}
