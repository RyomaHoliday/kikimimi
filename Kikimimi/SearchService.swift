import Foundation

enum WebSearchStatus: Equatable, Sendable {
    case wikipediaOnly, enabled, invalidKey, quotaExceeded, rateLimited, unreachable

    var label: String {
        switch self {
        case .wikipediaOnly: "Wikipedia"
        case .enabled: "Web ＋ Wikipedia"
        case .invalidKey: "Wikipedia（Webのキーを確認）"
        case .quotaExceeded: "Wikipedia（Webの利用枠に到達）"
        case .rateLimited: "Wikipedia（Webを一時停止）"
        case .unreachable: "Wikipedia（Webに接続できません）"
        }
    }

    var permanentlyDisabled: Bool { self == .invalidKey || self == .quotaExceeded }
}

enum SearchOutcome: Sendable {
    enum Provider: Sendable { case web, wikipedia }

    case found([SearchSource], Provider, retryableIfUnmatched: Bool = false)
    case noMatch
    case retryableFailure
}

actor SearchService {
    private let tavilyKey: String?
    private let session: URLSession
    private var webPausedUntil: Date?
    private var wikiPausedUntil: Date?
    private(set) var webStatus: WebSearchStatus
    nonisolated let statusUpdates: AsyncStream<WebSearchStatus>
    private let statusContinuation: AsyncStream<WebSearchStatus>.Continuation

    init(tavilyKey: String?, configuration: URLSessionConfiguration = .ephemeral) {
        self.tavilyKey = tavilyKey
        webStatus = tavilyKey == nil ? .wikipediaOnly : .enabled
        (statusUpdates, statusContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        statusContinuation.yield(webStatus)
        let config = configuration
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    }

    deinit { statusContinuation.finish() }

    func sources(for keyword: Keyword, language: ConversationLanguage) async -> SearchOutcome {
        let webResult = await web(term: keyword.term, language: language)
        if case .found = webResult { return webResult }
        let wikiResult = await wikipedia(term: keyword.term, language: language)
        guard case .retryableFailure = webResult else { return wikiResult }
        switch wikiResult {
        case let .found(sources, provider, _):
            return .found(sources, provider, retryableIfUnmatched: true)
        case .noMatch, .retryableFailure:
            return .retryableFailure
        }
    }

    func wikipedia(term: String, language: ConversationLanguage) async -> SearchOutcome {
        guard KeywordRules.isLookupTerm(term) else { return .noMatch }
        guard !Task.isCancelled, wikiPausedUntil.map({ Date() >= $0 }) ?? true else {
            return .retryableFailure
        }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "\(language.searchCode).wikipedia.org"
        url.path = "/w/api.php"
        let params = [
            "action": "query", "format": "json", "formatversion": "2",
            "prop": "extracts|pageprops|info", "ppprop": "disambiguation", "inprop": "url",
            "redirects": "1", "exintro": "1", "explaintext": "1", "exchars": "360", "titles": term
        ]
        url.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let endpoint = url.url else { return .noMatch }
        var request = URLRequest(url: endpoint)
        request.setValue("kikimimi/0.1 (https://github.com/RyomaHoliday/kikimimi)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .retryableFailure }
        if http.statusCode == 429 || http.statusCode == 503 {
            wikiPausedUntil = Self.retryDate(http)
        }
        guard http.statusCode == 200, let reply = try? JSONDecoder().decode(WikipediaReply.self, from: data),
              let pages = reply.query?.pages else { return .retryableFailure }

        let sources = pages.compactMap { page -> SearchSource? in
            guard page.pageprops?["disambiguation"] == nil,
                  let url = page.fullurl, url.scheme == "https",
                  let extract = page.extract?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !extract.isEmpty else { return nil }
            return SearchSource(title: page.title, url: url, excerpt: extract)
        }
        return sources.isEmpty ? .noMatch : .found(sources, .wikipedia)
    }

    private func web(term: String, language: ConversationLanguage) async -> SearchOutcome {
        guard KeywordRules.isLookupTerm(term), let tavilyKey, !webStatus.permanentlyDisabled else { return .noMatch }
        guard !Task.isCancelled, webPausedUntil.map({ Date() >= $0 }) ?? true else {
            return .retryableFailure
        }
        webPausedUntil = nil

        var request = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(tavilyKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONEncoder().encode(WebQuery(query: term, language: language.searchCode, country: language == .japanese ? "japan" : nil))
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            if !Task.isCancelled, !webStatus.permanentlyDisabled, webPausedUntil == nil {
                setWebStatus(.unreachable)
            }
            return .retryableFailure
        }

        switch http.statusCode {
        case 401, 403:
            if !webStatus.permanentlyDisabled { setWebStatus(.invalidKey) }
            return .noMatch
        case 432, 433:
            if !webStatus.permanentlyDisabled { setWebStatus(.quotaExceeded) }
            return .noMatch
        case 429:
            if !webStatus.permanentlyDisabled {
                webPausedUntil = max(webPausedUntil ?? .distantPast, Self.retryDate(http))
                setWebStatus(.rateLimited)
            }
            return .retryableFailure
        case 200:
            guard let response = try? JSONDecoder().decode(WebReply.self, from: data) else {
                if !webStatus.permanentlyDisabled, webPausedUntil == nil { setWebStatus(.unreachable) }
                return .retryableFailure
            }
            if !webStatus.permanentlyDisabled, webPausedUntil == nil { setWebStatus(.enabled) }
            var seenURLs = Set<URL>()
            let pages = response.results.prefix(3).compactMap { result -> SearchSource? in
                guard (result.url.scheme == "https" || result.url.scheme == "http"),
                      result.url.host() != nil, result.url.user == nil, result.url.password == nil,
                      let text = result.raw_content,
                      let excerpt = Self.passage(in: text, around: term),
                      seenURLs.insert(result.url).inserted else { return nil }
                return SearchSource(title: result.title, url: result.url, excerpt: excerpt)
            }
            return pages.isEmpty ? .noMatch : .found(pages, .web)
        default:
            if !webStatus.permanentlyDisabled, webPausedUntil == nil { setWebStatus(.unreachable) }
            return .retryableFailure
        }
    }

    private func setWebStatus(_ status: WebSearchStatus) {
        guard status != webStatus else { return }
        webStatus = status
        statusContinuation.yield(status)
    }

    private static func passage(in text: String, around term: String) -> String? {
        let sample = text.prefix(60_000)
        let text = sample.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        let match = text.range(of: term, options: [.caseInsensitive, .widthInsensitive])
        let start = match.map {
            text.index($0.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
        } ?? text.startIndex
        let end = text.index(start, offsetBy: 190, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[start..<end])
    }

    private static func retryDate(_ response: HTTPURLResponse) -> Date {
        let now = Date()
        guard let value = response.value(forHTTPHeaderField: "Retry-After")
        else { return now.addingTimeInterval(60) }
        if let seconds = Double(value), seconds.isFinite {
            return now.addingTimeInterval(max(60, seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        return max(now.addingTimeInterval(60), formatter.date(from: value) ?? now)
    }
}

private struct WebQuery: Encodable {
    let query: String
    let language: String
    let country: String?
    let search_depth = "basic"
    let max_results = 3
    let include_answer = false
    let include_raw_content = "text"
    let auto_parameters = false
}

private struct WebReply: Decodable {
    struct Result: Decodable {
        let title: String
        let url: URL
        let raw_content: String?
    }

    let results: [Result]
}

private struct WikipediaReply: Decodable {
    struct Query: Decodable {
        struct Page: Decodable {
            let title: String
            let extract: String?
            let fullurl: URL?
            let pageprops: [String: String]?
        }
        let pages: [Page]
    }
    let query: Query?
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
