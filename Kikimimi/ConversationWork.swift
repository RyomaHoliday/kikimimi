import Foundation

struct ConversationWork {
    enum Step {
        case wait
        case extract(TranscriptWindow.Extraction)
        case finish
    }

    private enum Stage {
        case recording, finishingAudio, draining, ended
    }

    private var stage = Stage.recording
    private var revision = 0
    private var extracting = false
    private var activeLookups = Set<UUID>()

    var acceptsResults: Bool { stage != .ended }

    mutating func stopRecording() {
        if stage == .recording { stage = .finishingAudio }
    }

    mutating func finishAudio() {
        if stage == .finishingAudio { stage = .draining }
    }

    mutating func end() {
        stage = .ended
        activeLookups.removeAll()
        extracting = false
    }

    mutating func next(in window: inout TranscriptWindow, now: ContinuousClock.Instant) -> Step {
        guard (stage == .recording || stage == .draining), !extracting, activeLookups.count < 2
        else { return .wait }

        if let input = window.nextExtraction(after: revision, now: now) {
            revision = input.throughRevision
            extracting = true
            return .extract(input)
        }
        return stage == .draining && activeLookups.isEmpty ? .finish : .wait
    }

    mutating func finishExtraction() {
        extracting = false
    }

    mutating func startLookup(_ batch: UUID) {
        if acceptsResults { activeLookups.insert(batch) }
    }

    mutating func finishLookup(_ batch: UUID) {
        activeLookups.remove(batch)
    }
}

struct LookupLedger {
    private var inFlight = Set<String>()
    private var completed = Set<String>()
    private var retryAfter: [String: ContinuousClock.Instant] = [:]

    mutating func begin(_ term: String, now: ContinuousClock.Instant) -> Bool {
        let key = KeywordRules.key(term)
        guard !completed.contains(key), !inFlight.contains(key),
              retryAfter[key].map({ now >= $0 }) ?? true else { return false }
        retryAfter.removeValue(forKey: key)
        inFlight.insert(key)
        return true
    }

    mutating func finish(_ term: String, retryable: Bool, now: ContinuousClock.Instant) {
        let key = KeywordRules.key(term)
        guard inFlight.remove(key) != nil else { return }
        if retryable {
            // Keep the next extraction eligible, without repeatedly trying in the same cycle.
            retryAfter[key] = now + .seconds(3)
        } else {
            completed.insert(key)
        }
    }
}
