import CoreMedia
import Foundation
import Speech
import SwiftUI
import os

@MainActor
@Observable
final class ConversationSession {
    static let extractionInterval = 15
    private static let finishingTimeout = Duration.seconds(20)

    enum Phase: Equatable {
        case idle, preparing, listening, finishing, stopped
    }

    private(set) var phase = Phase.idle
    private(set) var status = ""
    private(set) var transcript = ""
    private var cueList = CueList()
    var cues: [Cue] { cueList.items }
    var errorMessage: String?
    private(set) var startedAt: Date?
    private(set) var webStatus = WebSearchStatus.wikipediaOnly

    @ObservationIgnored var summaryLength: SummaryLength = .standard
    @ObservationIgnored private var language = ConversationLanguage.japanese
    @ObservationIgnored private var speech: SpeechService?
    @ObservationIgnored private var search: SearchService?
    @ObservationIgnored private var window = TranscriptWindow()
    @ObservationIgnored private var work = ConversationWork()
    @ObservationIgnored private var ledger = LookupLedger()
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var extraction: Task<Void, Never>?
    @ObservationIgnored private var lookups: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var statusWatcher: Task<Void, Never>?
    @ObservationIgnored private var finalization: Task<Void, Never>?
    @ObservationIgnored private var finishTimer: Task<Void, Never>?
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private let clock = ContinuousClock()

    func start(language: ConversationLanguage, useWeb: Bool, keepAwake: Bool) {
        guard phase == .idle else { return }
        sessionID = UUID()
        let id = sessionID
        self.language = language
        work = ConversationWork()
        phase = .preparing
        status = "モデルを確認中…"
        let service = SpeechService()
        speech = service
        startup = Task { [weak self] in
            guard let self, self.isCurrent(id) else { return }
            do {
                try LocalModel.checkReadiness(language: language)
                let key = useWeb ? (try? TavilyKeyStore.read()) : nil
                webStatus = key == nil ? .wikipediaOnly : .enabled
                let search = SearchService(tavilyKey: key)
                self.search = search
                observeSearchStatus(search.statusUpdates, id: id)

                try await service.start(language: language) { [weak self] text in
                    guard let self, self.isCurrent(id) else { return }
                    self.status = text
                } onText: { [weak self] result in
                    guard let self, self.isCurrent(id),
                          self.phase == .listening || self.phase == .finishing else { return }
                    let now = self.clock.now
                    self.window.update(
                        String(result.text.characters), isFinal: result.isFinal,
                        audioStart: result.range.start.seconds, audioEnd: result.range.end.seconds, now: now
                    )
                    if self.phase == .listening {
                        self.transcript = self.window.snapshot(now: now, limit: 220)
                    }
                } onFailure: { [weak self] message in
                    guard let self, self.isCurrent(id), self.phase == .listening else { return }
                    self.stop()
                    self.errorMessage = message
                }
                guard isCurrent(id) else {
                    service.cancel()
                    return
                }
                phase = .listening
                startedAt = Date()
                UIApplication.shared.isIdleTimerDisabled = keepAwake
                scheduleBatches(id: id)
            } catch {
                guard isCurrent(id) else { return }
                end()
                errorMessage = error.localizedDescription
            }
        }
    }

    func stop() {
        guard phase == .listening, let speech else { return }
        let id = sessionID
        phase = .finishing
        work.stopRecording()
        ticker?.cancel()
        ticker = nil
        speech.finishInput()
        startedAt = nil
        transcript = ""
        UIApplication.shared.isIdleTimerDisabled = false

        finalization = Task { [weak self] in
            do {
                try await speech.finalize()
            } catch {
                // An unavailable analyzer must not prevent the results already received from draining.
                speech.cancel()
            }
            guard let self, self.isCurrent(id) else { return }
            self.work.finishAudio()
            self.processNext(id: id)
        }
        finishTimer = Task { [weak self] in
            do { try await Task.sleep(for: Self.finishingTimeout) } catch { return }
            guard let self, self.isCurrent(id), self.phase == .finishing else { return }
            self.completeStop()
        }
    }

    func end() {
        clearWorkers()
        ledger = LookupLedger()
        cueList = CueList()
        phase = .idle
    }

    private func completeStop() {
        clearWorkers()
        phase = .stopped
    }

    private func clearWorkers() {
        sessionID = UUID()
        work.end()
        startup?.cancel()
        ticker?.cancel()
        extraction?.cancel()
        lookups.values.forEach { $0.cancel() }
        statusWatcher?.cancel()
        finalization?.cancel()
        finishTimer?.cancel()
        startup = nil
        ticker = nil
        extraction = nil
        lookups.removeAll()
        statusWatcher = nil
        finalization = nil
        finishTimer = nil
        speech?.cancel()
        speech = nil
        search = nil
        window = TranscriptWindow()
        transcript = ""
        startedAt = nil
        status = ""
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func observeSearchStatus(_ updates: AsyncStream<WebSearchStatus>, id: UUID) {
        statusWatcher = Task { [weak self] in
            for await status in updates {
                guard let self, self.isCurrent(id) else { return }
                self.webStatus = status
            }
        }
    }

    private func isCurrent(_ id: UUID) -> Bool {
        sessionID == id && work.acceptsResults && !Task.isCancelled
    }

    private func scheduleBatches(id: UUID) {
        let interval = Duration.seconds(Self.extractionInterval)
        ticker = Task { [weak self] in
            let clock = ContinuousClock()
            var nextBatch = clock.now + interval
            while !Task.isCancelled {
                do { try await clock.sleep(until: min(nextBatch, clock.now + .seconds(1))) } catch { return }
                guard let self, self.isCurrent(id), self.phase == .listening else { return }
                let now = clock.now
                self.transcript = self.window.snapshot(now: now, limit: 220)
                guard now >= nextBatch else { continue }
                nextBatch += interval
                if nextBatch <= now { nextBatch = now + interval }
                self.processNext(id: id)
            }
        }
    }

    private func processNext(id: UUID) {
        switch work.next(in: &window, now: clock.now) {
        case .wait:
            return
        case .finish:
            completeStop()
        case let .extract(input):
            let deadline = clock.now + .seconds(60 - Self.extractionInterval)
            let language = self.language
            extraction = Task { [weak self] in
                guard let self, self.isCurrent(id) else { return }
                defer {
                    if self.isCurrent(id) {
                        self.extraction = nil
                        self.work.finishExtraction()
                        if self.phase == .finishing { self.processNext(id: id) }
                    }
                }
                guard let terms = try? await LocalModel.extract(
                    from: input.text, language: language,
                    excluding: self.cueList.items.map(\.term)
                ),
                      self.isCurrent(id) else { return }
                #if DEBUG
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "kikimimi", category: "extraction")
                    .debug("Keyword extraction completed (\(terms.count, privacy: .public) candidates)")
                #endif
                guard self.clock.now < deadline else { return }
                self.beginLookups(terms, id: id, deadline: deadline)
            }
        }
    }

    private func beginLookups(_ extracted: [Keyword], id: UUID, deadline: ContinuousClock.Instant) {
        guard let search else { return }
        let now = clock.now
        let terms = extracted.filter { keyword in
            KeywordRules.isLookupTerm(keyword.term) && !cueList.contains(keyword.term)
                && ledger.begin(keyword.term, now: now)
        }
        guard !terms.isEmpty else { return }

        let batchID = UUID()
        let language = self.language
        work.startLookup(batchID)
        lookups[batchID] = Task { [weak self] in
            guard let self, self.isCurrent(id) else { return }
            defer {
                if self.isCurrent(id) {
                    self.lookups.removeValue(forKey: batchID)
                    self.work.finishLookup(batchID)
                    if self.phase == .finishing { self.processNext(id: id) }
                }
            }
            let length = self.summaryLength
            let results = await KeywordLookup.resolve(terms, language: language, search: search) { matches in
                try Task.checkCancellation()
                return try await LocalModel.summarize(matches, language: language, length: length)
            }
            guard self.isCurrent(id) else { return }
            let now = self.clock.now
            if now >= deadline {
                for term in terms { self.ledger.finish(term.term, retryable: true, now: now) }
                return
            }
            for result in results {
                let term = result.keyword
                self.ledger.finish(term.term, retryable: result.retryable, now: now)
                if let cue = result.cue {
                    self.cueList.insert(cue)
                } else if !result.retryable, !term.suggestions.isEmpty {
                    self.cueList.insert(Cue(term: term.term, detail: .suggestions(term.suggestions)))
                }
            }
        }
    }
}
