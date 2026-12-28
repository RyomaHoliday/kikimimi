import Foundation

struct LookedUpKeyword: Sendable {
    let keyword: Keyword
    let sources: [SearchSource]
}

struct KeywordResolution {
    let keyword: Keyword
    let cue: Cue?
    let retryable: Bool
}

enum KeywordLookup {
    static func resolve(
        _ terms: [Keyword],
        language: ConversationLanguage,
        search: SearchService,
        summarize: @Sendable ([LookedUpKeyword]) async throws -> [Cue]
    ) async -> [KeywordResolution] {
        var outcomes = await fetch(terms) { keyword in
            await search.sources(for: keyword, language: language)
        }
        guard !Task.isCancelled else { return [] }
        let first = await summarizeMatches(terms, outcomes: outcomes, using: summarize)

        // Web pages alone are not a match. Retry terms the model could not ground in them.
        let unresolved = terms.filter { term in
            guard case .found(_, .web, _) = outcomes[term.term] else { return false }
            return first?[term.term] == nil && first != nil
        }
        let wiki = await fetch(unresolved) { keyword in
            await search.wikipedia(term: keyword.term, language: language)
        }
        guard !Task.isCancelled else { return [] }
        let second = await summarizeMatches(unresolved, outcomes: wiki, using: summarize)
        outcomes.merge(wiki) { _, fallback in fallback }

        return terms.map { keyword in
            let cue = first?[keyword.term] ?? second?[keyword.term]
            let retryable: Bool
            switch outcomes[keyword.term] {
            case .retryableFailure:
                retryable = true
            case let .found(_, _, retryableIfUnmatched):
                let summaryFailed = wiki[keyword.term] != nil ? second == nil : first == nil
                retryable = cue == nil && (summaryFailed || retryableIfUnmatched)
            default:
                retryable = false
            }
            return KeywordResolution(keyword: keyword, cue: cue, retryable: retryable)
        }
    }

    private static func summarizeMatches(
        _ terms: [Keyword], outcomes: [String: SearchOutcome],
        using summarize: @Sendable ([LookedUpKeyword]) async throws -> [Cue]
    ) async -> [String: Cue]? {
        let matches = terms.compactMap { term -> LookedUpKeyword? in
            guard case let .found(sources, _, _) = outcomes[term.term] else { return nil }
            return LookedUpKeyword(keyword: term, sources: sources)
        }
        guard !matches.isEmpty else { return [:] }
        guard let cues = try? await summarize(matches) else { return nil }
        return Dictionary(cues.map { ($0.term, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func fetch(
        _ terms: [Keyword], search: @escaping @Sendable (Keyword) async -> SearchOutcome
    ) async -> [String: SearchOutcome] {
        await withTaskGroup(of: (String, SearchOutcome).self) { group in
            for term in terms {
                group.addTask { (term.term, await search(term)) }
            }
            var outcomes: [String: SearchOutcome] = [:]
            for await (term, outcome) in group { outcomes[term] = outcome }
            return outcomes
        }
    }
}
