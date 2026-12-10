import Foundation
import AVFoundation

/// The live, passing sign that an assistant is using the app right now: it drives the "AI agent is working…" banner.
/// Every allowed call counts (reads too). Bursts coalesce — calls from the same client within `burstWindow` collapse
/// into one banner with a running count — and the banner hides `lingerSeconds` after the last call. Ported from
/// Verbinal's AgentLiveActivity (canfar-mac, MPL-2.0, same author); plan: dev_info/agent-transparency-plan.md, A4.
@MainActor
final class AgentLiveActivity: ObservableObject {
    static let shared = AgentLiveActivity()

    struct Banner: Equatable, Identifiable {
        let id: UUID
        /// The client, e.g. "claude-ai 0.1.0" — kept for accessibility and tests; the banner says "AI agent".
        let origin: String
        var latestTool: String
        var count: Int
        let startedAt: Date
    }

    @Published private(set) var banner: Banner?
    /// Settings ▸ AI Agent ▸ Autonomy ▸ Show activity snackbar.
    @Published var isEnabled: Bool {
        didSet { if persists { AppDefaults.store.set(isEnabled, forKey: Self.enabledKey) }; if !isEnabled { dismiss() } }
    }

    private let burstWindow: TimeInterval = 2.5
    private let lingerSeconds: TimeInterval = 3.0
    private var lastCallAt: Date?
    private var hideTask: Task<Void, Never>?
    private let persists: Bool
    private static let enabledKey = "verbinal-code.agent.showActivitySnackbar"

    /// `enabledOverride` keeps a test instance in memory, so a test never switches the person's banner off.
    init(enabledOverride: Bool? = nil) {
        AppDefaults.store.register(defaults: [Self.enabledKey: true])
        persists = enabledOverride == nil
        isEnabled = enabledOverride ?? AppDefaults.store.bool(forKey: Self.enabledKey)
    }

    /// One call. `now` is injectable for tests.
    func record(origin: String, tool: String, at now: Date = Date()) {
        guard isEnabled else { return }
        if var current = banner, current.origin == origin, let last = lastCallAt, now.timeIntervalSince(last) <= burstWindow {
            current.count += 1
            current.latestTool = tool
            banner = current
        } else {
            banner = Banner(id: UUID(), origin: origin, latestTool: tool, count: 1, startedAt: now)
        }
        lastCallAt = now
        hideTask?.cancel()
        let linger = lingerSeconds
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(linger * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    func dismiss() {
        hideTask?.cancel()
        banner = nil
    }
}

/// The two moments worth a sound.
enum AgentCue: CaseIterable, Sendable {
    /// An agent has started calling tools.
    case started
    /// It has gone quiet again.
    case finished

    var fileName: String { self == .started ? "agent-start" : "agent-stop" }
}

/// A stream of calls as the two moments worth hearing. An agent at work calls many times a second; a sound on each
/// would be a stutter, not a cue — so only the edges count.
struct AgentCueTracker {
    private(set) var active = false
    /// A call: `.started` on the first after quiet, nil while it goes on.
    mutating func activity() -> AgentCue? { defer { active = true }; return active ? nil : .started }
    /// Quiet for long enough: `.finished` once, nil when already quiet.
    mutating func idle() -> AgentCue? { defer { active = false }; return active ? .finished : nil }
}

/// Two short sounds, so an assistant's arrival and departure are noticed without being watched for — by someone
/// reading code in another window. Verbinal's own files (agent-start.wav / agent-stop.wav, shared with Verbinal for
/// Windows and Linux), so the family sounds alike. Ported from Verbinal's AgentSounds.
@MainActor
final class AgentSounds: ObservableObject {
    static let shared = AgentSounds()
    /// How long without a call before the agent counts as gone quiet — the banner's own burst window.
    nonisolated static let quietAfter: Duration = .seconds(2.5)
    private static let enabledKey = "verbinal-code.agent.sounds"

    /// Settings ▸ AI Agent ▸ Autonomy ▸ Play a sound when an agent starts and stops.
    @Published var isEnabled: Bool {
        didSet { if persists { AppDefaults.store.set(isEnabled, forKey: Self.enabledKey) } }
    }

    private var tracker = AgentCueTracker()
    private var quietTimer: Task<Void, Never>?
    private let persists: Bool
    /// Where a test hears the cues instead of the speaker.
    private let heard: (@MainActor (AgentCue) -> Void)?
    private let quiet: Duration

    /// `enabledOverride`, `heard` and `quiet` are for tests: in memory, silent, quick.
    init(enabledOverride: Bool? = nil, quiet: Duration = AgentSounds.quietAfter, heard: (@MainActor (AgentCue) -> Void)? = nil) {
        AppDefaults.store.register(defaults: [Self.enabledKey: true])
        persists = enabledOverride == nil
        isEnabled = enabledOverride ?? AppDefaults.store.bool(forKey: Self.enabledKey)
        self.heard = heard
        self.quiet = quiet
    }

    /// An agent called a tool.
    func agentCalled() {
        if let cue = tracker.activity() { cueIfEnabled(cue) }
        quietTimer?.cancel()
        let quiet = quiet
        quietTimer = Task { [weak self] in
            try? await Task.sleep(for: quiet)
            guard !Task.isCancelled, let self, let cue = self.tracker.idle() else { return }
            self.cueIfEnabled(cue)
        }
    }

    /// Read per cue, so turning them off takes effect on the next one.
    private func cueIfEnabled(_ cue: AgentCue) {
        guard isEnabled else { return }
        if let heard { heard(cue) } else { sound(cue) }
    }

    /// Silent in every case it cannot play — switched off, not bundled, no audio device: an app that made noise about
    /// not making a noise would be worse than quiet.
    private func sound(_ cue: AgentCue) {
        CuePlayer.shared.play(cue, from: Self.url(for: cue))   // off the main actor: making and starting a player cost ~86 ms there (plan F15)
    }

    /// The players, on a queue of their own. One per cue, reused: replaying rewinds it rather than stacking a second
    /// sound over the first.
    private final class CuePlayer: @unchecked Sendable {
        static let shared = CuePlayer()
        private let queue = DispatchQueue(label: "verbinal.agent-cue-sound", qos: .userInitiated)
        private var players: [AgentCue: AVAudioPlayer] = [:]   // touched on `queue` only
        func play(_ cue: AgentCue, from url: URL?) {
            queue.async {
                if self.players[cue] == nil, let url, let player = try? AVAudioPlayer(contentsOf: url) {
                    player.volume = 0.6
                    player.prepareToPlay()
                    self.players[cue] = player
                }
                guard let player = self.players[cue] else { return }
                player.currentTime = 0
                player.play()
            }
        }
    }

    /// The cue's file: in the app's Resources (the Xcode build copies Resources/Sounds there), or in the SwiftPM
    /// resource bundle beside a `swift run` binary.
    static func url(for cue: AgentCue) -> URL? {
        if let url = Bundle.main.url(forResource: cue.fileName, withExtension: "wav")
            ?? Bundle.main.url(forResource: cue.fileName, withExtension: "wav", subdirectory: "Sounds") { return url }
        let dirs = [Bundle.main.resourceURL, Bundle.main.executableURL?.deletingLastPathComponent()].compactMap { $0 }
        for dir in dirs {
            if let bundle = Bundle(url: dir.appendingPathComponent("VerbinalCode_VerbinalCode.bundle")),
               let url = bundle.url(forResource: cue.fileName, withExtension: "wav", subdirectory: "Sounds")
                ?? bundle.url(forResource: cue.fileName, withExtension: "wav") { return url }
        }
        return nil
    }
}
