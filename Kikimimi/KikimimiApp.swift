import SwiftUI

@main
struct KikimimiApp: App {
    var body: some Scene {
        WindowGroup { ConversationView() }
    }
}

struct ConversationView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .headline) private var headlineSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12
    @State private var session = ConversationSession()
    @State private var showingSettings = false
    @State private var feed = CueFeed()
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @AppStorage("timelineTextSize") private var timelineTextSize = TimelineTextSize.standard
    @AppStorage("summaryLength") private var summaryLength = SummaryLength.standard
    @AppStorage("language") private var language = ConversationLanguage.japanese
    @AppStorage("useWeb") private var useWeb = true
    @AppStorage("keepAwake") private var keepAwake = true

    var body: some View {
        NavigationStack {
            Group {
                switch session.phase {
                case .idle:
                    idle
                case .preparing:
                    VStack(spacing: 16) {
                        ProgressView()
                        Text(session.status).font(.headline)
                        Button("キャンセル") { session.end() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .listening, .finishing, .stopped:
                    conversation
                }
            }
            .navigationTitle("kikimimi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if session.phase != .preparing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("設定", systemImage: "gearshape") { showingSettings = true }
                    }
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView(appearanceOnly: session.phase != .idle)
            }
            .onChange(of: summaryLength, initial: true) { _, length in
                session.summaryLength = length
            }
            .alert("kikimimi", isPresented: Binding(
                get: { session.errorMessage != nil },
                set: { if !$0 { session.errorMessage = nil } }
            )) {
                Button("閉じる") { session.errorMessage = nil }
            } message: {
                Text(session.errorMessage ?? "")
            }
        }
    }

    private var idle: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "waveform")
                    .font(.system(size: 54, weight: .medium))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("会話を聴く")
                    .font(.largeTitle.weight(.semibold))
                Text("会話に出た固有名詞や専門用語を調べ、短い概要を表示します。")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Button {
                    feed = CueFeed()
                    scrollPosition = ScrollPosition(edge: .top)
                    session.start(language: language, useWeb: useWeb, keepAwake: keepAwake)
                } label: {
                    Label("会話を開始", systemImage: "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("相手に声をかけてから開始してください。音声や文字起こしは保存せず、抽出した語だけを検索先へ送ります。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity)
        }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            conversationHeader
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if feed.visible.isEmpty {
                        Text(feed.pending.isEmpty
                             ? (session.phase == .listening ? "見つかったキーワードがここに並びます。" : "表示できるキーワードはありません。")
                             : "新着のキーワードはヘッダーから表示できます。")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 20)
                    }
                    ForEach(feed.visible) { cue in
                        keywordRow(cue)
                        Divider()
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollPosition($scrollPosition)
            .defaultScrollAnchor(.top)
            .onScrollGeometryChange(for: Bool.self, of: Self.isAtTop) { _, atTop in
                feed.isAtTop = atTop
            }
            .onScrollPhaseChange { _, phase, context in
                feed.isScrollActive = phase != .idle
                feed.isAtTop = Self.isAtTop(context.geometry)
            }

            VStack(spacing: 12) {
                if session.phase == .listening {
                    DisclosureGroup("直近の文字起こし", isExpanded: $feed.isTranscriptExpanded) {
                        Text(session.transcript.isEmpty ? "発話を待っています…" : session.transcript)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    }
                    .font(.subheadline)
                    Button(role: .destructive) {
                        feed.isTranscriptExpanded = false
                        session.stop()
                    } label: {
                        Label("録音を停止", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else if session.phase == .finishing {
                    ProgressView("最後の発話を処理中…")
                        .font(.subheadline)
                    Button("セッションを終了") {
                        feed = CueFeed()
                        session.end()
                    }
                    .font(.footnote)
                } else {
                    Button("セッションを終了") {
                        feed = CueFeed()
                        session.end()
                    }
                    .buttonStyle(.borderedProminent)
                    Text("終了すると、この会話のキーワードが消去されます。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .onChange(of: session.cues.map(\.id), initial: true) { _, _ in
            feed.receive(session.cues)
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .stopped { feed.isTranscriptExpanded = false }
        }
        .task(id: canShowNewCuesAutomatically) {
            guard canShowNewCuesAutomatically else { return }
            // Leave time for a newly started touch or disclosure to claim the list.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !Task.isCancelled, canShowNewCuesAutomatically else { return }
            if feed.showPendingIfIdle() { scrollPosition.scrollTo(edge: .top) }
        }
    }

    private var canShowNewCuesAutomatically: Bool {
        scenePhase == .active && !showingSettings && feed.canShowAutomatically
    }

    private var conversationHeader: some View {
        HStack(spacing: 9) {
            if session.phase == .listening {
                Circle().fill(.red).frame(width: 9, height: 9).accessibilityHidden(true)
                Text("録音中").fontWeight(.semibold)
                if let startedAt = session.startedAt {
                    Text(startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                }
            } else {
                Text("録音停止").fontWeight(.semibold)
            }
            Spacer()

            let showsNewCount = !feed.pending.isEmpty && !canShowNewCuesAutomatically
            ZStack(alignment: .trailing) {
                if session.phase == .listening {
                    Text(session.webStatus.label)
                        .font(.caption)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                        .opacity(showsNewCount ? 0 : 1)
                        .accessibilityHidden(showsNewCount)
                }

                // Reserve the button's height even while nothing is waiting.
                Button("新着\(max(1, feed.pending.count))件") {
                    feed.expandedCueID = nil
                    if feed.showPending() { scrollPosition.scrollTo(edge: .top) }
                }
                .buttonStyle(.bordered)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .opacity(showsNewCount ? 1 : 0)
                .allowsHitTesting(showsNewCount)
                .accessibilityHidden(!showsNewCount)
                .accessibilityHint("新着のキーワードを表示して一覧の先頭へ移動します")
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private nonisolated static func isAtTop(_ geometry: ScrollGeometry) -> Bool {
        geometry.contentOffset.y <= -geometry.contentInsets.top + 2
    }

    private func keywordRow(_ cue: Cue) -> some View {
        let isExpanded = feed.expandedCueID == cue.id
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                feed.expandedCueID = isExpanded ? nil : cue.id
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(cue.term)
                            .font(.system(size: headlineSize * textScale, weight: .semibold))
                            .foregroundStyle(.primary)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        Text(cue.createdAt, style: .time)
                            .font(.system(size: captionSize * textScale))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(dynamicTypeSize.isAccessibilitySize)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    if case let .overview(summary, _) = cue.detail {
                        Text(summaryLength.fit(summary, language: language))
                            .font(.system(size: bodySize * textScale))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 12)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "詳細を表示中" : "詳細を閉じています")

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    switch cue.detail {
                    case let .overview(_, sources):
                        searchLinks(for: cue.term, sources: sources)
                        let titles = sources.compactMap { source in
                            source.title.isEmpty ? source.url.host() : source.title
                        }
                        if !titles.isEmpty {
                            Text("参照  \(titles.joined(separator: " / "))")
                                .font(.system(size: captionSize * textScale))
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        }
                    case let .suggestions(suggestions):
                        Text("もしかして")
                            .font(.system(size: bodySize * textScale, weight: .semibold))
                        ForEach(suggestions) { suggestion in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(suggestion.term)
                                    .font(.system(size: bodySize * textScale))
                                searchLinks(for: suggestion.term)
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    private var textScale: CGFloat { CGFloat(timelineTextSize.scale) }

    private func searchLinks(for term: String, sources: [Cue.Source] = []) -> some View {
        let links = KeywordSearchLinks(term: term, language: language, sources: sources)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            if let url = links.google {
                Link("Googleで検索", destination: url)
                    .accessibilityHint("\(term)をGoogleで検索します")
            }
            if let url = links.wikipedia {
                Link(links.opensWikipediaArticle ? "Wikipediaで読む" : "Wikipediaで検索", destination: url)
                    .accessibilityHint("\(term)についてWikipediaを開きます")
            }
        }
        .font(.system(size: bodySize * textScale))
        .padding(.vertical, 6)
    }
}

private struct SettingsView: View {
    let appearanceOnly: Bool

    @Environment(\.dismiss) private var dismiss
    @AppStorage("timelineTextSize") private var timelineTextSize = TimelineTextSize.standard
    @AppStorage("summaryLength") private var summaryLength = SummaryLength.standard
    @AppStorage("language") private var language = ConversationLanguage.japanese
    @AppStorage("useWeb") private var useWeb = true
    @AppStorage("keepAwake") private var keepAwake = true
    @State private var newKey = ""
    @State private var hasKey = false
    @State private var keyError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("一覧の文字サイズ", selection: $timelineTextSize) {
                        ForEach(TimelineTextSize.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("要約の長さ", selection: $summaryLength) {
                        ForEach(SummaryLength.allCases) { length in
                            Text("\(length.label)（最大\(length.characterLimit(for: language))字）").tag(length)
                        }
                    }
                } header: {
                    Text("表示")
                } footer: {
                    Text("文字サイズは一覧全体に反映します。長い要約は設定を変更したあとに生成される項目から表示します。")
                }
                if !appearanceOnly {
                    Section("会話") {
                        Picker("認識言語", selection: $language) {
                            ForEach(ConversationLanguage.allCases) { Text($0.label).tag($0) }
                        }
                        LabeledContent("キーワード抽出", value: "\(ConversationSession.extractionInterval)秒ごと")
                        Toggle("録音中は画面を消灯しない", isOn: $keepAwake)
                    }
                    Section {
                        Toggle("Web検索を使う", isOn: $useWeb)
                        LabeledContent("Tavily APIキー", value: hasKey ? "登録済み" : "未登録")
                        SecureField(hasKey ? "新しいAPIキー" : "APIキーを入力", text: $newKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("APIキーを保存") {
                            updateKey {
                                try TavilyKeyStore.save(newKey)
                                useWeb = true
                            }
                        }
                        .disabled(newKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if hasKey {
                            Button("APIキーを削除", role: .destructive) {
                                updateKey { try TavilyKeyStore.remove() }
                            }
                        }
                        Link("TavilyでAPIキーを発行", destination: URL(string: "https://app.tavily.com/")!)
                    } header: {
                        Text("検索")
                    } footer: {
                        Text("APIキーはこの端末のKeychainに保存します。未登録、またはWeb検索がオフの場合はWikipediaを使います。")
                    }
                    Section("プライバシー") {
                        Text("音声、文字起こし、会話の文脈は端末内で処理します。検索先へ送るのは抽出した語です。")
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("設定")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
            .onAppear {
                guard !appearanceOnly else { return }
                do { hasKey = try TavilyKeyStore.read() != nil } catch { keyError = error.localizedDescription }
            }
            .alert("APIキー", isPresented: Binding(
                get: { keyError != nil },
                set: { if !$0 { keyError = nil } }
            )) {
                Button("閉じる") { keyError = nil }
            } message: {
                Text(keyError ?? "")
            }
        }
    }

    private func updateKey(_ action: () throws -> Void) {
        do {
            try action()
            newKey = ""
            hasKey = try TavilyKeyStore.read() != nil
        } catch {
            keyError = error.localizedDescription
        }
    }
}
