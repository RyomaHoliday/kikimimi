# kikimimi

<img src="Kikimimi/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" alt="kikimimiのアプリアイコン">

会話に出てきた固有名詞や専門用語を調べ、短い要約を表示するiPhoneアプリです。文字起こし、用語の抽出、要約は端末上で行います。日本語と英語に対応しています。

## 主な機能

- **会話中の用語検索** — 約15秒間隔でキーワードを抽出します。一般的な用語や、同じ会話ですでに表示した語は除外します。
- **新着タイムライン** — 見出し、要約、時刻が並びます。閲覧中に届いた項目は「新着○件」にまとまり、タップすると表示できます。先頭で操作していないときは自動で追加します。
- **検索と聞き違いの候補** — 詳細からGoogleやWikipediaで調べられます。概要が得られない語には、候補があれば「もしかして」を表示します。
- **表示設定** — 一覧の文字サイズと要約の長さを3段階から選べます。日本語の要約は最大60・100・150字です。

## ビルドと起動

iOS 26以降を搭載した、Apple Intelligenceが利用できるiPhoneと、対応SDKを含むXcodeが必要です。

1. `Kikimimi.xcodeproj` をXcodeで開きます。
2. Kikimimiターゲットの **Signing & Capabilities** で自分のTeamを選びます。署名設定をGitの管理外に置く場合は、リポジトリのルートに `Signing.local.xcconfig` を作り、`DEVELOPMENT_TEAM = <自分のTeam ID>` を設定します。
3. iPhoneを実行先に選んで **Run** します。デベロッパモードや開発用証明書の信頼を求められた場合は、端末の案内に従います。
4. 初回はApple Intelligenceと文字起こし用モデルの取得が済んでいることを確認します。「会話を開始」をタップし、マイクへのアクセスを許可します。

### Web検索を有効にする

自分の端末でビルドしてTavilyを使う場合は、[Tavilyダッシュボード](https://app.tavily.com/)で発行したAPIキーをアプリの **設定 → Tavily APIキー** に入力します。キーは端末のKeychainに保存されます。プロジェクトをビルドするためのAPIキーは不要です。

TavilyのBasic検索で最大3ページの本文を取得し、端末上で要約します。キー未登録、Web検索オフ、利用枠超過、または本文から要約を作れない場合はWikipediaを試します。料金や利用枠はTavilyのアカウントで確認してください。[Tavily検索API](https://docs.tavily.com/documentation/api-reference/endpoint/search) · [Tavilyの料金と利用枠](https://help.tavily.com/articles/8298987937-billing-credits-usage-limits)

## データの扱い

- 録音を始める前に、会話の相手に知らせてください。録音中は画面に状態を表示します。
- 音声はファイルに書き出しません。文字起こしとキーワードは会話中にメモリで扱い、セッション終了時に消去します。
- WikipediaやTavilyへの自動検索で送る会話由来のデータは抽出した検索語です。私的な氏名や連絡先を除くようにしていますが、抽出の判定は完全ではありません。GoogleやWikipediaのリンクをタップした場合は、該当する語をその検索先で開きます。
- 「録音を停止」でマイクを閉じます。取得済みの音声と処理中のキューは最長20秒だけ処理します。「セッションを終了」で残りの処理を中止し、一覧を消去します。

## テスト

Macのスモークテストでは検索APIを模した応答を使います。実際の音声、外部APIへの接続、APIキーは必要ありません。

```sh
test_dir="$(mktemp -d)"
xcrun swiftc -module-cache-path "$test_dir/ModuleCache" -swift-version 6 \
  Kikimimi/Models.swift Kikimimi/ConversationWork.swift \
  Kikimimi/SearchService.swift Kikimimi/KeywordLookup.swift Tests/Smoke.swift \
  -o "$test_dir/kikimimi-smoke"
"$test_dir/kikimimi-smoke"
```

実機でのキュー表示までの時間、機内モード、画面ロック中の動作、バッテリー消費は端末や利用条件に依存します。
