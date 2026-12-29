import Foundation

enum ConversationLanguage: String, CaseIterable, Identifiable, Sendable {
    case japanese = "ja-JP"
    case english = "en-US"

    var id: String { rawValue }
    var label: String { self == .japanese ? "日本語" : "English" }
    var searchCode: String { self == .japanese ? "ja" : "en" }
}

enum TimelineTextSize: String, CaseIterable, Identifiable {
    case small, standard, large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: "小"
        case .standard: "標準"
        case .large: "大"
        }
    }

    var scale: Double {
        switch self {
        case .small: 0.9
        case .standard: 1
        case .large: 1.2
        }
    }
}

enum SummaryLength: String, CaseIterable, Identifiable, Sendable {
    case brief, standard, detailed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .brief: "短め"
        case .standard: "標準"
        case .detailed: "詳しめ"
        }
    }

    func characterLimit(for language: ConversationLanguage) -> Int {
        switch (self, language) {
        case (.brief, .japanese): 60
        case (.standard, .japanese): 100
        case (.detailed, .japanese): 150
        case (.brief, .english): 110
        case (.standard, .english): 180
        case (.detailed, .english): 260
        }
    }

    var maximumSentences: Int { self == .brief ? 1 : 2 }

    var tokensPerResult: Int {
        switch self {
        case .brief: 150
        case .standard: 220
        case .detailed: 300
        }
    }

    func fit(_ summary: String, language: ConversationLanguage) -> String {
        let limit = characterLimit(for: language)
        guard summary.count > limit else { return summary }
        let prefix = summary.prefix(limit)
        let terminators = language == .japanese ? "。！？" : ".!?"
        if let end = prefix.lastIndex(where: { terminators.contains($0) }),
           prefix.distance(from: prefix.startIndex, to: end) >= limit / 2 {
            return String(prefix[...end])
        }

        let clipped = prefix.dropLast()
        if language == .english, let end = clipped.lastIndex(where: \.isWhitespace) {
            return String(clipped[..<end]) + "…"
        }
        return String(clipped).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

struct Keyword: Sendable {
    let term: String
    let context: String
    let suggestions: [KeywordSuggestion]
    /// 1 (low) to 5 (high): how much a listener would benefit from a gloss right now.
    let priority: Int
    let category: String

    init(term: String, context: String, alternatives: [String] = [], priority: Int = 3, category: String = "") {
        self.term = term
        self.context = context
        self.suggestions = KeywordSuggestion.filtered(alternatives, original: term)
        self.priority = min(5, max(1, priority))
        self.category = category
    }

    /// Deduplicate by normalized term (keeping the highest-priority copy), then
    /// order by priority, preserving extraction order within the same priority.
    static func ranked(_ keywords: [Keyword], limit: Int = 3) -> [Keyword] {
        var best: [String: (index: Int, keyword: Keyword)] = [:]
        for (index, keyword) in keywords.enumerated() {
            let key = KeywordRules.key(keyword.term)
            if let existing = best[key], existing.keyword.priority >= keyword.priority { continue }
            best[key] = (index, keyword)
        }
        return best.values
            .sorted { lhs, rhs in
                lhs.keyword.priority != rhs.keyword.priority
                    ? lhs.keyword.priority > rhs.keyword.priority
                    : lhs.index < rhs.index
            }
            .prefix(limit)
            .map(\.keyword)
    }
}

struct KeywordSuggestion: Identifiable, Sendable {
    let term: String

    var id: String { KeywordRules.key(term) }

    static func filtered(_ alternatives: [String], original: String) -> [Self] {
        var seen: Set<String> = [KeywordRules.key(original)]
        var suggestions: [Self] = []
        for candidate in alternatives {
            let term = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard KeywordRules.isLookupTerm(term), seen.insert(KeywordRules.key(term)).inserted
            else { continue }
            suggestions.append(Self(term: term))
            if suggestions.count == 2 { break }
        }
        return suggestions
    }
}

struct KeywordSearchLinks {
    let google: URL?
    let wikipedia: URL?
    let opensWikipediaArticle: Bool

    init(term: String, language: ConversationLanguage, sources: [Cue.Source] = []) {
        google = Self.searchURL(host: "www.google.com", path: "/search", parameter: "q", term: term)

        let host = "\(language.searchCode).wikipedia.org"
        let article = sources.first { source in
            guard let address = URLComponents(url: source.url, resolvingAgainstBaseURL: false),
                  address.scheme == "https", let articleHost = address.host,
                  articleHost.hasSuffix(".wikipedia.org"), address.port == nil,
                  address.user == nil, address.password == nil, address.query == nil
            else { return false }
            return address.path.hasPrefix("/wiki/")
        }?.url
        opensWikipediaArticle = article != nil
        wikipedia = article ?? Self.searchURL(
            host: host, path: "/wiki/Special:Search", parameter: "search", term: term
        )
    }

    private static func searchURL(host: String, path: String, parameter: String, term: String) -> URL? {
        var url = URLComponents()
        url.scheme = "https"
        url.host = host
        url.path = path
        url.queryItems = [URLQueryItem(name: parameter, value: term)]
        // Search forms treat literal "+" as a space.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }
}

struct SearchSource: Sendable {
    let title: String
    let url: URL
    let excerpt: String
}

struct Cue: Identifiable {
    struct Source: Identifiable {
        let title: String
        let url: URL
        var id: URL { url }
    }

    enum Detail {
        case overview(summary: String, sources: [Source])
        case suggestions([KeywordSuggestion])
    }

    let id = UUID()
    let createdAt = Date()
    let term: String
    let canonicalName: String?
    let detail: Detail

    init(term: String, canonicalName: String? = nil, detail: Detail) {
        self.term = term
        self.canonicalName = canonicalName
        self.detail = detail
    }
}

struct CueList {
    private(set) var items: [Cue] = []
    private var displayedTerms = Set<String>()
    private var displayedWikipediaArticles = Set<URL>()

    func contains(_ term: String) -> Bool {
        displayedTerms.contains(KeywordRules.key(term))
    }

    mutating func insert(_ cue: Cue) {
        guard KeywordRules.isLookupTerm(cue.term), !contains(cue.term) else { return }
        let canonical = cue.canonicalName.flatMap { KeywordRules.isLookupTerm($0) ? $0 : nil }
        if let canonical, contains(canonical) { return }

        let item: Cue
        switch cue.detail {
        case let .overview(_, sources):
            if let article = wikipediaArticle(in: sources, canonical: canonical),
               !displayedWikipediaArticles.insert(article).inserted { return }
            item = cue
        case let .suggestions(suggestions):
            let fresh = suggestions.filter { !contains($0.term) }
            guard !fresh.isEmpty else { return }
            item = Cue(term: cue.term, detail: .suggestions(fresh))
        }

        displayedTerms.insert(KeywordRules.key(cue.term))
        if let canonical { displayedTerms.insert(KeywordRules.key(canonical)) }
        items.insert(item, at: 0)
    }

    private func wikipediaArticle(in sources: [Cue.Source], canonical: String?) -> URL? {
        // A shared reference alone does not identify a term when an overview cites several pages.
        let canonicalKey = canonical.map(KeywordRules.key)
        for source in sources {
            guard sources.count == 1 || canonicalKey == KeywordRules.key(source.title) else { continue }
            guard var address = URLComponents(url: source.url, resolvingAgainstBaseURL: false),
                  let host = address.host, host.hasSuffix(".wikipedia.org"), address.path.hasPrefix("/wiki/")
            else { continue }
            address.scheme = "https"
            address.host = host.replacingOccurrences(of: ".m.wikipedia.org", with: ".wikipedia.org")
            address.query = nil
            address.fragment = nil
            return address.url
        }
        return nil
    }
}

struct CueFeed {
    private(set) var visible: [Cue] = []
    private(set) var pending: [Cue] = []
    var isAtTop = true
    var isScrollActive = false
    var expandedCueID: UUID?
    var isTranscriptExpanded = false

    var canShowAutomatically: Bool {
        !pending.isEmpty && isAtTop && !isScrollActive && expandedCueID == nil && !isTranscriptExpanded
    }

    mutating func receive(_ cues: [Cue]) {
        // A session only prepends cues until it clears the list.
        if cues.isEmpty {
            visible.removeAll()
            pending.removeAll()
            return
        }

        let visibleIDs = Set(visible.map(\.id))
        pending = cues.filter { !visibleIDs.contains($0.id) }
    }

    @discardableResult
    mutating func showPending() -> Bool {
        guard !pending.isEmpty else { return false }
        visible.insert(contentsOf: pending, at: 0)
        pending.removeAll()
        return true
    }

    @discardableResult
    mutating func showPendingIfIdle() -> Bool {
        guard canShowAutomatically else { return false }
        return showPending()
    }
}

struct TranscriptWindow {
    struct Extraction {
        let text: String
        let throughRevision: Int
    }

    private struct Segment {
        let text: String
        let receivedAt: ContinuousClock.Instant
        let audioStart: Double
        let revision: Int
    }

    private var confirmed: [Segment] = []
    private var partial: Segment?
    private var revision = 0

    mutating func update(
        _ text: String, isFinal: Bool, audioStart: Double, audioEnd: Double, now: ContinuousClock.Instant
    ) {
        prune(now: now)
        let clipped = String(text.suffix(650))
        if !isFinal, partial?.text == clipped, partial?.audioStart == audioStart { return }
        revision += 1
        let segment = Segment(text: clipped, receivedAt: now, audioStart: audioStart, revision: revision)
        if isFinal {
            if !segment.text.isEmpty { confirmed.append(segment) }
            if confirmed.count > 64 { confirmed.removeFirst(confirmed.count - 64) }
            if let partial, partial.audioStart < audioEnd { self.partial = nil }
        } else {
            partial = segment.text.isEmpty ? nil : segment
        }
    }

    mutating func snapshot(
        now: ContinuousClock.Instant, limit: Int, lookback: Duration = .seconds(45)
    ) -> String {
        prune(now: now)
        let cutoff = now - lookback
        var recent = confirmed.filter { $0.receivedAt > cutoff }.map(\.text)
        if let partial, partial.receivedAt > cutoff { recent.append(partial.text) }
        return String(recent.joined(separator: " ").suffix(limit))
    }

    mutating func nextExtraction(after cursor: Int, now: ContinuousClock.Instant) -> Extraction? {
        prune(now: now)
        let segments = (confirmed + (partial.map { [$0] } ?? [])).sorted { $0.revision < $1.revision }
        guard let firstNew = segments.firstIndex(where: { $0.revision > cursor }) else { return nil }

        let limit = 650
        var text = segments[firstNew].text
        var through = segments[firstNew].revision
        for segment in segments.dropFirst(firstNew + 1) {
            guard text.count + 1 + segment.text.count <= limit else { break }
            text += " " + segment.text
            through = segment.revision
        }

        // Reuse a little context without displacing speech that has never been processed.
        let cutoff = segments[firstNew].receivedAt - .seconds(5)
        let overlap = segments.prefix(firstNew).filter { $0.receivedAt > cutoff }.map(\.text).joined(separator: " ")
        let context = overlap.suffix(max(0, limit - text.count - 1))
        if !context.isEmpty { text = String(context) + " " + text }
        return Extraction(text: text, throughRevision: through)
    }

    private mutating func prune(now: ContinuousClock.Instant) {
        let cutoff = now - .seconds(45)
        confirmed.removeAll { $0.receivedAt <= cutoff }
        if let partial, partial.receivedAt <= cutoff { self.partial = nil }
    }
}

enum KeywordRules {
    private static let common = Set([
        "会議", "ミーティング", "打ち合わせ", "打合せ", "資料", "会議資料", "打ち合わせ資料",
        "議事録", "報告書", "仕事", "職場", "関係者", "関係書籍", "関連書籍", "シンポジウム",
        "ステージ裏", "すいません", "すみません", "ごめんなさい", "ありがとうございます",
        "会社", "企業", "学校", "予定", "連絡", "情報", "管理", "システム", "サービス", "データ",
        "プロジェクト", "チーム", "イベント", "ニュース", "商品", "価格", "旅行", "電車",
        "食事", "料理", "レストラン", "お店", "音楽", "映画", "本", "動画", "ゲーム", "アプリ",
        "検索", "スマホ", "パソコン", "インターネット", "ウェブサイト", "ソフトウェア", "人工知能", "AI",
        "今日", "明日", "昨日", "今週", "来週", "先週", "今年", "来年", "去年", "時間", "天気",
        "午前", "午後", "朝", "昼", "夜", "週末", "平日", "休日", "最近", "今度", "前回", "次回",
        "meeting", "meetings", "document", "documents", "work", "company", "school", "schedule",
        "report", "team", "project", "data", "system", "service", "event", "news", "restaurant",
        "music", "movie", "movies", "film", "book", "video", "search", "software", "app",
        "phone", "computer", "internet", "website", "information", "management", "artificial intelligence", "ai"
    ].map { key($0) })

    static func key(_ term: String) -> String {
        let folded = term.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        let kana = folded.applyingTransform(.hiraganaToKatakana, reverse: true) ?? folded
        return kana.precomposedStringWithCanonicalMapping
            .filter { !$0.isWhitespace && (!$0.isPunctuation || $0 == "#") }
    }

    static func lookupTerm(from heard: String, in transcript: String, isPublicPerson: Bool) -> String? {
        let term = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allows(term, in: transcript) else { return nil }
        guard isPublicPerson,
              let suffix = ["さん", "先生", "さま", "様", "氏", "くん", "君", "ちゃん"].first(where: { term.hasSuffix($0) })
        else { return term }

        let name = term.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let shortKanjiName = name.count <= 2
            && name.unicodeScalars.allSatisfy { (0x3400...0x9FFF).contains($0.value) }
        guard !shortKanjiName, isLookupTerm(name) else { return nil }
        return name
    }

    static func hasExpectedSubject(_ summary: String, term: String, language: ConversationLanguage) -> Bool {
        let leads = [term, "「\(term)」", "『\(term)』", "\"\(term)\""]
        let predicates = language == .japanese
            ? ["は", "とは"]
            : [" is ", " was ", " are ", " were ", " refers to ", " means "]
        for lead in leads {
            guard let match = summary.range(of: lead, options: [.anchored, .caseInsensitive, .widthInsensitive])
            else { continue }
            let rest = summary[match.upperBound...]
            if predicates.contains(where: { rest.lowercased().hasPrefix($0) }) { return true }
        }
        return false
    }

    static func allows(_ term: String, in transcript: String) -> Bool {
        isLookupTerm(term) && key(transcript).contains(key(term))
    }

    static func isLookupTerm(_ term: String) -> Bool {
        let normalized = key(term)
        let addressCheck = term.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCompatibilityMapping
        return normalized.count >= 2 && term.count <= 55 && !common.contains(normalized)
            && !addressCheck.contains("@") && !addressCheck.contains("://") && !addressCheck.contains("|")
            && (addressCheck.range(of: #"\bwww\."#, options: .regularExpression) == nil)
            && addressCheck.filter(\.isNumber).count < 7
            && !addressCheck.contains(where: \.isNewline)
    }
}
