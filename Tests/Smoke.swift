import Foundation
import Synchronization

@main
enum Smoke {
    static func main() async {
        check(TimelineTextSize.allCases.map(\.scale) == [0.9, 1, 1.2], "three ordered timeline sizes")
        let lengths = SummaryLength.allCases
        check(lengths.map { $0.characterLimit(for: .japanese) } == [60, 100, 150],
              "three Japanese summary limits")
        check(lengths.map { $0.characterLimit(for: .english) } == [110, 180, 260],
              "three English summary limits")
        let firstSentence = "情報理論とは、情報の量や通信の限界を数学的に扱う分野で、データ圧縮や誤り訂正を考える基礎にもなる。"
        let overviewText = firstSentence + "さらに、通信路の容量を調べることで、雑音がある環境で情報をどこまで正確に伝えられるかを考えられる。"
        check(SummaryLength.brief.fit(overviewText, language: .japanese) == firstSentence,
              "shortening an existing summary stops at a complete sentence when available")
        check(SummaryLength.detailed.fit(overviewText, language: .japanese) == overviewText,
              "a longer setting preserves the complete available text")
        let longJapanese = "情報理論は" + String(repeating: "長い説明", count: 60)
        check(lengths.map { $0.fit(longJapanese, language: .japanese).count } == [60, 100, 150],
              "bound an overlong sentence at each selected limit")
        let longEnglish = "Information theory is " + String(repeating: "mathematical analysis ", count: 14)
        let briefEnglish = SummaryLength.brief.fit(longEnglish, language: .english)
        check(briefEnglish.count <= 110
              && ["mathematical…", "analysis…"].contains(where: { briefEnglish.hasSuffix($0) }),
              "English fallback truncates between words")

        let now = ContinuousClock().now
        var window = TranscriptWindow()
        window.update("音楽", isFinal: false, audioStart: 0, audioEnd: 1, now: now)
        window.update("音楽の話", isFinal: true, audioStart: 0, audioEnd: 2, now: now)
        check(window.snapshot(now: now, limit: 20) == "音楽の話", "final replaces volatile text")
        window.update("ポスト構造主義", isFinal: false, audioStart: 3, audioEnd: 4, now: now + .seconds(1))
        check(window.snapshot(now: now + .seconds(45), limit: 20) == "ポスト構造主義", "old segments expire")
        check(window.snapshot(now: now + .seconds(46), limit: 20).isEmpty, "volatile text expires too")
        window.update("古い確定発話", isFinal: true, audioStart: 4, audioEnd: 8, now: now + .seconds(50))
        window.update("新しい発話", isFinal: true, audioStart: 8, audioEnd: 11, now: now + .seconds(75))
        check(window.snapshot(now: now + .seconds(78), limit: 20, lookback: .seconds(20)) == "新しい発話",
              "extract from recent speech without changing transcript retention")
        check(window.snapshot(now: now + .seconds(78), limit: 20) == "古い確定発話 新しい発話",
              "short extraction snapshot does not prune displayed history")
        check(!KeywordRules.allows("会議", in: "会議の予定です"), "general words filtered")
        check(!KeywordRules.allows("存在しない語", in: "会議の予定です"), "model cannot invent lookup terms")
        check(!KeywordRules.allows("foo@example.com", in: "foo@example.com"), "email filtered")
        check(!KeywordRules.allows("dev＠example.com", in: "dev＠example.com"), "full-width contact details filtered")
        check(!KeywordRules.isLookupTerm("https：／／example.com"), "full-width URL filtered")
        check(KeywordRules.key("Ｍａｒｋ・フィッシャー") == KeywordRules.key("mark フィッシャー"), "normalize duplicates")
        check(KeywordRules.allows("C++", in: "C++の話"), "technical term preserved")

        for term in ["会議資料", "みーてぃんぐ", "ニュース", "アプリ", "ＡＩ", "PROJECT", "artificial intelligence"] {
            check(!KeywordRules.isLookupTerm(term), "discard generic vocabulary: \(term)")
        }
        check(!KeywordRules.isLookupTerm("今日"), "reject everyday time words")
        let ranked = Keyword.ranked([
            Keyword(term: "周辺的な語", context: "", priority: 2),
            Keyword(term: "Kubernetes", context: "", priority: 5),
            Keyword(term: "kubernetes", context: "", priority: 4),
            Keyword(term: "中程度の用語", context: "", priority: 3),
            Keyword(term: "もう一つの用語", context: "", priority: 3)
        ])
        check(ranked.map(\.term) == ["Kubernetes", "中程度の用語", "もう一つの用語"],
              "rank by priority, deduplicate, and cap at three")
        check(Keyword(term: "x", context: "", priority: 99).priority == 5, "clamp priority")
        check(KeywordRules.isLookupTerm("人工知能学会"), "a specific name can contain a common word")
        check(KeywordRules.isLookupTerm("ポスト構造主義"), "keep specialized terms")

        let author = "ミナト・サンプル"
        let withHonorific = author + "さん"
        let withoutHonorific = KeywordRules.lookupTerm(
            from: withHonorific, in: "\(withHonorific)の小説を読んだ", isPublicPerson: true
        )
        check(withoutHonorific == author, "search public names without honorifics")
        check(KeywordRules.lookupTerm(from: "佐藤さん", in: "佐藤さんに会った", isPublicPerson: true) == nil,
              "reject bare short surnames followed by an honorific")
        check(KeywordRules.lookupTerm(from: "こぐまさん", in: "こぐまさんを見た", isPublicPerson: false) == "こぐまさん",
              "preserve a title ending in さん")
        for term in ["関係者", "関係書籍", "シンポジウム", "ステージ裏", "すいません"] {
            check(!KeywordRules.isLookupTerm(term), "filter ordinary words from the reported list")
        }

        check(!KeywordRules.hasExpectedSubject(
            "「すいません」は謝罪や感謝の気持ちを伝える際に使う言葉です。",
            term: "関係者", language: .japanese
        ), "reject a summary for a different query")
        check(!KeywordRules.hasExpectedSubject(
            "情報理論は通信や情報を定量的に扱う分野です。",
            term: "情報", language: .japanese
        ), "reject a longer name with the same prefix")
        check(KeywordRules.hasExpectedSubject(
            "「情報理論」とは情報を数学的に扱う分野です。",
            term: "情報理論", language: .japanese
        ), "accept the correct quoted Japanese subject")
        check(KeywordRules.hasExpectedSubject(
            "Kubernetes is a container orchestration system.", term: "kubernetes", language: .english
        ), "accept a case-insensitive English subject")
        check(!KeywordRules.hasExpectedSubject(
            "SwiftUI is a UI framework.", term: "Swift", language: .english
        ), "keep English subject boundaries")

        var cues = CueList()
        let articleSource = Cue.Source(
            title: "Kubernetes", url: URL(string: "https://en.wikipedia.org/wiki/Kubernetes")!
        )
        let overview = Cue.Detail.overview(summary: "説明", sources: [articleSource])
        cues.insert(Cue(term: "会議資料", detail: overview))
        check(cues.items.isEmpty, "reject generic terms even if an overview was produced")
        cues.insert(Cue(term: "クバネティス", canonicalName: "Kubernetes", detail: overview))
        cues.insert(Cue(term: "くばねてぃす", detail: overview))
        cues.insert(Cue(term: "Ｋｕｂｅｒｎｅｔｅｓ", detail: overview))
        cues.insert(Cue(term: "クバネテス", detail: .overview(summary: "説明", sources: [
            .init(title: "Kubernetes", url: URL(string: "https://en.m.wikipedia.org/wiki/Kubernetes#History")!)
        ])))
        cues.insert(Cue(term: "くーばねてす", detail: .suggestions([.init(term: "Kubernetes")])))
        check(cues.items.map(\.term) == ["クバネティス"],
              "ignore repeated display terms, grounded aliases, equivalent Wiki articles, and known suggestions")

        let sharedSources = [articleSource, Cue.Source(title: "公式ガイド", url: URL(string: "https://example.org/")!)]
        cues.insert(Cue(term: "コンテナオーケストレーション", detail: .overview(summary: "説明", sources: sharedSources)))
        check(cues.items.count == 2, "an overview may share references with an unrelated keyword")
        check(!CueList().contains("Kubernetes"), "deduplication is per session")
        var people = CueList()
        people.insert(Cue(term: author, detail: overview))
        if let withoutHonorific { people.insert(Cue(term: withoutHonorific, detail: overview)) }
        check(people.items.count == 1, "keep one row for a public name with and without its honorific")

        var feed = CueFeed()
        let first = Cue(term: "情報理論", detail: overview)
        let second = Cue(term: "ポスト構造主義", detail: overview)
        let third = Cue(term: "クバネティス", detail: overview)
        let fourth = Cue(term: "ミナト・サンプル", detail: overview)
        feed.receive([first])
        check(feed.showPendingIfIdle() && feed.visible.map(\.id) == [first.id],
              "show the first cue automatically when idle at the top")

        feed.isScrollActive = true
        feed.receive([second, first])
        feed.receive([third, second, first])
        check(!feed.showPendingIfIdle() && feed.pending.count == 2 && feed.visible.map(\.id) == [first.id],
              "stage arrivals during an active scroll without moving visible rows")
        feed.isScrollActive = false
        feed.isAtTop = false
        check(!feed.showPendingIfIdle(), "keep arrivals staged when reading away from the top")

        feed.isAtTop = true
        feed.expandedCueID = first.id
        check(!feed.showPendingIfIdle(), "hold arrivals while a detail is open")
        feed.expandedCueID = nil
        feed.isTranscriptExpanded = true
        check(!feed.showPendingIfIdle(), "hold arrivals while reading the transcript")
        feed.isTranscriptExpanded = false
        feed.isAtTop = false
        check(feed.showPending() && feed.visible.map(\.id) == [third.id, second.id, first.id] && feed.pending.isEmpty,
              "a manual tap reveals all pending cues in newest-first order")

        feed.isAtTop = true
        feed.receive([fourth, third, second, first])
        check(feed.showPendingIfIdle() && feed.visible.first?.id == fourth.id,
              "new results resume automatic display at the idle top")
        feed.receive([fourth, third, second, first])
        check(feed.pending.isEmpty, "a repeat snapshot must not queue already visible cues")
        feed.receive([])
        check(feed.visible.isEmpty && feed.pending.isEmpty, "ending a session clears visible and pending cues")

        let suggestions = KeywordSuggestion.filtered(
            ["クバネティス", "someone@example.org", " Kubernetes ", "Ｋｕｂｅｒｎｅｔｅｓ", "C++ 入門 &事例", "別の候補"],
            original: "クバネティス"
        )
        check(suggestions.map(\.term) == ["Kubernetes", "C++ 入門 &事例"],
              "at most two plausible display terms after filtering the original and duplicate spellings")
        let term = suggestions[1].term
        let english = KeywordSearchLinks(term: term, language: .english)
        guard let google = english.google, let wikipedia = english.wikipedia else {
            preconditionFailure("Missing search links")
        }
        check(google.host() == "www.google.com" && google.path() == "/search", "Google search destination")
        let googleQuery = URLComponents(url: google, resolvingAgainstBaseURL: false)
        check(googleQuery?.queryItems == [URLQueryItem(name: "q", value: term)],
              "only the selected term forms the Google query")
        check(googleQuery?.percentEncodedQuery?.contains("C%2B%2B") == true, "preserve plus signs in Google Search")

        check(wikipedia.host() == "en.wikipedia.org" && wikipedia.path() == "/wiki/Special:Search",
              "Wikipedia search opens the selected language")
        let wikiQuery = URLComponents(url: wikipedia, resolvingAgainstBaseURL: false)
        check(wikiQuery?.queryItems == [URLQueryItem(name: "search", value: term)]
              && wikiQuery?.percentEncodedQuery?.contains("C%2B%2B") == true, "preserve the full Wikipedia query")

        let sources: [Cue.Source] = [
            .init(title: "別のサイト", url: URL(string: "https://example.org/wiki/test")!),
            .init(title: "不正なホスト", url: URL(string: "https://ja.wikipedia.org.example.org/wiki/test")!)
        ]
        let fallback = KeywordSearchLinks(term: term, language: .japanese, sources: sources)
        check(fallback.wikipedia?.host() == "ja.wikipedia.org" && !fallback.opensWikipediaArticle,
              "non-Wikipedia evidence does not become a destination")
        let article = URL(string: "https://ja.wikipedia.org/wiki/C%2B%2B")!
        let found = KeywordSearchLinks(
            term: term, language: .japanese, sources: sources + [.init(title: "C++", url: article)]
        )
        check(found.wikipedia == article && found.opensWikipediaArticle, "prioritize a cited Wikipedia article")
        let citedEnglish = URL(string: "https://en.wikipedia.org/wiki/C%2B%2B")!
        let crossLanguage = KeywordSearchLinks(
            term: "C++", language: .japanese, sources: [.init(title: "C++", url: citedEnglish)]
        )
        check(crossLanguage.wikipedia == citedEnglish, "open the cited article even in a different language")
        checkConversationWork()

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SearchFixture.self]
        let search = SearchService(tavilyKey: "fixture-token", configuration: config)

        let results = pages(from: await search.sources(for: keyword("新しい店"), language: .japanese))
        check(results.map { $0.url.host() ?? "" } == ["example.org", "example.net", "example.com"],
              "return at most three distinct search pages")
        check(results.first?.excerpt.contains("本文の説明") == true
              && results.allSatisfy { !$0.excerpt.contains("検索結果のスニペット") },
              "use page text around the term, without search snippets")
        check(results.allSatisfy { $0.excerpt.count <= 190 }, "bound page text for the local model")

        let missingBody = pages(from: await search.sources(for: keyword("情報理論"), language: .japanese))
        check(missingBody.first?.url.host() == "ja.wikipedia.org", "fall back when page text is missing")

        let fallbackResults = await KeywordLookup.resolve(
            [keyword("複雑適応系")], language: .japanese, search: search
        ) { matches in
            matches.compactMap { result -> Cue? in
                guard let wiki = result.sources.first(where: { $0.url.host() == "ja.wikipedia.org" })
                else { return nil }
                return Cue(term: result.keyword.term, detail: .overview(
                    summary: "説明", sources: [.init(title: wiki.title, url: wiki.url)]
                ))
            }
        }
        check(fallbackResults.first?.cue != nil && fallbackResults.first?.retryable == false,
              "Wikipedia provides a cue when a nonempty Web result cannot support an overview")

        let noKey = SearchService(tavilyKey: nil, configuration: config)
        let wikiOnly = pages(from: await noKey.sources(for: keyword("ポスト構造主義"), language: .japanese))
        check(wikiOnly.first?.url.host() == "ja.wikipedia.org", "keyless search goes straight to Wikipedia")
        let cpp = pages(from: await noKey.sources(for: keyword("C++"), language: .japanese))
        check(cpp.first?.title == "C++", "Wikipedia API lookup preserves plus signs")

        let privateLookup = await search.sources(for: keyword("dev＠example.com"), language: .japanese)
        if case .noMatch = privateLookup {} else { check(false, "contact details never reach either API") }

        let exhausted = pages(from: await search.sources(for: keyword("ポスト構造主義"), language: .japanese))
        check(exhausted.first?.url.host() == "ja.wikipedia.org", "credit exhaustion falls back to Wikipedia")
        var statusReader = search.statusUpdates.makeAsyncIterator()
        check(await statusReader.next() == .quotaExceeded, "credit exhaustion publishes the Wikipedia fallback state")
        let paused = pages(from: await search.sources(for: keyword("新しい店"), language: .japanese))
        check(paused.isEmpty, "no further Tavily requests after credit exhaustion")

        let invalid = SearchService(tavilyKey: "invalid-token", configuration: config)
        _ = await invalid.sources(for: keyword("情報理論"), language: .japanese)
        check(await invalid.webStatus == .invalidKey, "an invalid key sets an actionable fallback state")
        await checkNetworkRecovery()
        print("Smoke checks passed")
    }

    private static func checkConversationWork() {
        let clock = ContinuousClock()
        let start = clock.now
        var window = TranscriptWindow()
        var work = ConversationWork()
        window.update("先行する語", isFinal: true, audioStart: 12, audioEnd: 13, now: start + .seconds(13))
        guard case .extract = work.next(in: &window, now: start + .seconds(15)) else {
            return check(false, "initial extraction starts")
        }
        window.update("取りこぼしていた用語", isFinal: true, audioStart: 19, audioEnd: 20, now: start + .seconds(20))
        guard case .wait = work.next(in: &window, now: start + .seconds(30)) else {
            return check(false, "a busy extraction defers the tick")
        }
        work.finishExtraction()
        guard case let .extract(batch) = work.next(in: &window, now: start + .seconds(45)) else {
            return check(false, "the first available tick resumes at the saved revision")
        }
        check(batch.text.contains("取りこぼしていた用語"), "the skipped audio survives the 20-second sliding window")
        work.finishExtraction()
        guard case .wait = work.next(in: &window, now: start + .seconds(46)) else {
            return check(false, "do not replay a consumed snapshot")
        }

        var longWindow = TranscriptWindow()
        var pressure = ConversationWork()
        let first = UUID()
        let second = UUID()
        pressure.startLookup(first)
        pressure.startLookup(second)
        longWindow.update(String(repeating: "前", count: 400), isFinal: true, audioStart: 1, audioEnd: 2, now: start)
        longWindow.update(String(repeating: "後", count: 400), isFinal: true, audioStart: 2, audioEnd: 3, now: start)
        guard case .wait = pressure.next(in: &longWindow, now: start) else {
            return check(false, "busy lookups must not consume unprocessed speech")
        }
        pressure.finishLookup(first)
        guard case let .extract(front) = pressure.next(in: &longWindow, now: start),
              front.text.contains("前"), !front.text.contains("後") else {
            return check(false, "start with the oldest unprocessed text under the prompt limit")
        }
        pressure.finishExtraction()
        guard case let .extract(back) = pressure.next(in: &longWindow, now: start), back.text.contains("後") else {
            return check(false, "overflow resumes at the next revision")
        }

        var tail = TranscriptWindow()
        var stopping = ConversationWork()
        let search = UUID()
        stopping.startLookup(search)
        tail.update("最後の発話の途中", isFinal: false, audioStart: 8, audioEnd: 9, now: start)
        stopping.stopRecording()
        guard case .wait = stopping.next(in: &tail, now: start), stopping.acceptsResults else {
            return check(false, "stop holds processing for the finalized tail but still accepts results")
        }
        tail.update("最後の確定用語", isFinal: true, audioStart: 8, audioEnd: 10, now: start)
        stopping.finishAudio()
        guard case let .extract(final) = stopping.next(in: &tail, now: start) else {
            return check(false, "stop schedules a final extraction even before the first 15-second tick")
        }
        check(final.text == "最後の確定用語", "final speech replaces its preliminary transcript")
        let finalLookup = UUID()
        stopping.startLookup(finalLookup)
        stopping.finishExtraction()
        guard case .wait = stopping.next(in: &tail, now: start) else {
            return check(false, "do not finish while an existing search is still working")
        }
        stopping.finishLookup(search)
        guard case .wait = stopping.next(in: &tail, now: start) else {
            return check(false, "a lookup from the finalized tail may still publish a cue")
        }
        stopping.finishLookup(finalLookup)
        guard case .finish = stopping.next(in: &tail, now: start) else {
            return check(false, "finish once the final extraction and existing searches have drained")
        }
        stopping.end()
        check(!stopping.acceptsResults, "explicit end or timeout rejects late results")
    }

    private static func checkNetworkRecovery() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecoveryFixture.self]
        let search = SearchService(tavilyKey: "fixture-token", configuration: config)
        let term = keyword("再帰ニューラルネットワーク")
        let now = ContinuousClock().now
        var ledger = LookupLedger()
        check(ledger.begin(term.term, now: now), "first network attempt is eligible")
        let offline = await KeywordLookup.resolve([term], language: .japanese, search: search) { _ in [] }
        check(offline.first?.retryable == true && offline.first?.cue == nil, "offline is neither a match nor a terminal miss")
        ledger.finish(term.term, retryable: offline.first?.retryable == true, now: now)
        check(await search.webStatus == .unreachable, "show the connection state during the outage")
        check(!ledger.begin(term.term, now: now), "do not immediately repeat a failed request in the same tick")

        let weakWiki = await KeywordLookup.resolve([keyword("ベイズ更新")], language: .japanese, search: search) { matches in
            check(matches.first?.sources.first?.url.host() == "ja.wikipedia.org", "attempt Wikipedia during a Web outage")
            return []
        }
        check(weakWiki.first?.retryable == true, "an unsupported Wikipedia result during a Web outage is not terminal")

        RecoveryFixture.restore()
        let recovered = now + .seconds(15)
        check(ledger.begin(term.term, now: recovered), "the same term can be retried in the same session")
        let online = await KeywordLookup.resolve([term], language: .japanese, search: search) { matches in
            matches.map { Cue(term: $0.keyword.term, detail: .overview(summary: "説明", sources: [])) }
        }
        check(online.first?.cue != nil && online.first?.retryable == false, "the retried term resolves after connectivity returns")
        ledger.finish(term.term, retryable: online.first?.retryable == true, now: recovered)
        check(!ledger.begin(term.term, now: recovered + .seconds(15)), "successful lookups remain deduplicated")
        check(await search.webStatus == .enabled, "the Web status recovers after a successful request")

        check(ledger.begin("別の検索語", now: now), "a definitive miss still starts once")
        ledger.finish("別の検索語", retryable: false, now: now)
        check(!ledger.begin("別の検索語", now: recovered), "a definitive no-match remains cached")
    }

    private static func pages(from outcome: SearchOutcome) -> [SearchSource] {
        if case let .found(pages, _, _) = outcome { return pages }
        return []
    }

    private static func keyword(_ term: String) -> Keyword {
        Keyword(term: term, context: "never sent to search")
    }
}

private func check(_ condition: Bool, _ message: String) {
    if !condition {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

private final class SearchFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { preconditionFailure("Missing URL") }
        if url.host == "ja.wikipedia.org" {
            check(request.value(forHTTPHeaderField: "Authorization") == nil, "Tavily key stays off Wikipedia")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let title = items?.first(where: { $0.name == "titles" })?.value
            if title == "C++" {
                check(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery?.contains("titles=C%2B%2B") == true,
                      "the actual MediaWiki API request escapes each plus")
                reply(200, #"{"query":{"pages":[{"title":"C++","fullurl":"https://ja.wikipedia.org/wiki/C%2B%2B","extract":"プログラミング言語。"}]}}"#)
            } else if title == "ポスト構造主義" || title == "情報理論" || title == "複雑適応系" {
                reply(200, #"{"query":{"pages":[{"title":"記事","fullurl":"https://ja.wikipedia.org/wiki/Test","extract":"用語についての記事の導入。"}]}}"#)
            } else {
                reply(200, #"{"query":{"pages":[{"title":"新しい店","missing":true}]}}"#)
            }
        } else {
            check(url.host == "api.tavily.com" && request.httpMethod == "POST", "Tavily endpoint")
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer invalid-token" {
                reply(401, "{}")
                return
            }
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token", "key in bearer header")
            let data = request.httpBody ?? readBody()
            guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { preconditionFailure("Missing JSON payload") }
            check(payload["search_depth"] as? String == "basic" && payload["include_answer"] as? Bool == false,
                  "basic search without a cloud answer")
            check(Set(payload.keys) == [
                "query", "language", "country", "search_depth", "max_results",
                "include_answer", "include_raw_content", "auto_parameters"
            ], "only term and search options are sent")
            check(payload["max_results"] as? Int == 3 && payload["include_raw_content"] as? String == "text",
                  "request actual text for three results")
            switch payload["query"] as? String {
            case "ポスト構造主義":
                reply(432, "{}")
            case "情報理論":
                reply(200, #"{"results":[{"title":"情報理論","url":"https://example.org/info","content":"検索結果のスニペット","raw_content":null}]}"#)
            case "複雑適応系":
                reply(200, #"{"results":[{"title":"無関係な記事","url":"https://example.org/unrelated","raw_content":"検索語の説明を含まない本文。"}]}"#)
            case "新しい店":
                let intro = String(repeating: "サイトの案内。", count: 40)
                reply(200, """
                    {"results":[
                      {"title":"公式サイト","url":"https://example.org/","content":"検索結果のスニペット","raw_content":"\(intro) 新しい店についての本文の説明。"},
                      {"title":"地域情報","url":"https://example.net/","content":"検索結果のスニペット","raw_content":"新しい店の地域向け案内。"},
                      {"title":"店舗紹介","url":"https://example.com/","content":"検索結果のスニペット","raw_content":"新しい店の紹介記事。"},
                      {"title":"関連情報","url":"https://example.edu/","raw_content":"別の掲載ページ。"}
                    ]}
                    """)
            default:
                check(false, "unexpected query")
            }
        }
    }

    override func stopLoading() {}

    private func reply(_ status: Int, _ json: String) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func readBody() -> Data {
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let size = stream.read(&buffer, maxLength: buffer.count)
            if size <= 0 { break }
            data.append(contentsOf: buffer.prefix(size))
        }
        return data
    }
}

private final class RecoveryFixture: URLProtocol, @unchecked Sendable {
    private static let online = Mutex(false)

    static func restore() { online.withLock { $0 = true } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard Self.online.withLock({ $0 }) else {
            if let url = request.url, url.host() == "ja.wikipedia.org",
               URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(URLQueryItem(name: "titles", value: "ベイズ更新")) == true {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(
                    #"{"query":{"pages":[{"title":"ベイズ更新","fullurl":"https://ja.wikipedia.org/wiki/Test","extract":"確率論への案内。"}]}}"#.utf8
                ))
                client?.urlProtocolDidFinishLoading(self)
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
            return
        }
        check(request.url?.host() == "api.tavily.com", "the restored Web request can resolve without a fallback")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let body = #"{"results":[{"title":"再帰ニューラルネットワーク","url":"https://example.org/rnn","raw_content":"再帰接続を持つニューラルネットワーク。"}]}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
