---
title: テスト基盤の導入メモ
description: 新テストアーキテクチャの実現手段・ツール選定・本番および既存テスト改修の要点と落とし穴
updated: 2026-12-31
---

# テスト基盤の導入メモ

> [テストアーキテクチャ](test-architecture.md) の実現方法。導入が済み、コードと設定が正本になったら削除する。

## ランナーと並列化

- **採用**: **XCTest と Swift Testing のターゲット単位ハイブリッド構成**（Swift 6.4.2 ツールチェーン同梱）。`Orbe` の実環境・共有状態からの隔離（`TestIsolation`）が要らない独立ライブラリテストターゲット（`OrbePathsTests`, `OrbeSessionLogTests`, `OrbeReportTests`, `OrbeSoundTests`, `OrbeEditorCoreTests` および新設する純ロジック・CLI/MCP コアテストターゲット）から Swift Testing（`import Testing`）を段階導入してプロセス内並列実行を効かせる。一方、`Orbe` 本体の実環境・プロセス全域の共有状態を隔離する必要がある結合テストターゲット（`OrbeTests`）は、テストメソッドごとの明示的な呼び出しなしに `OrbeTestCase` の継承だけで隔離ハーネスを自動起動する仕組みを維持するため XCTest 一本に留める。XCTest 全量の並列化としては、ビルド済みバンドルを `(bundle, target)` 単位の動的チャンクへ分割し、`scripts/ci-test.sh`（実体 `scripts/ci-test-runner.py`）から `xctest` を同一ランナー内で並列直接起動する構成（既定 2 並列）を導入済み。
- **棄却**:
  - **Swift Testing への全面一括移行**: 既存 4,447 関数の一括変換リスクが高く、`XCTestObservationCenter` 相当の自動実行フックがないため `OrbeTests` で隔離漏れを招く。また `Orbe` 本体の `static var *Override` 16 箇所と、テストの環境変数の差し替え（`TestEnvironment.set`）を全廃するまでインプロセス並列化できない。
  - **XCTest のみの継続（`--parallel` 有効化）**: テストメソッドごとにプロセスを起動し、そのたびに 112 MB の `OrbeTests` を読み込むため重い。また、パラメータ化・`TestScoping`・ケース単位の繰り返し実行（`ST-0024`）・JSON Event Stream を使えない。
  - **同一ターゲット（`OrbeTests`）内での XCTest と Swift Testing の混在**: macOS の `swift test` は XCTest と Swift Testing を別プロセスで起動するため、Swift Testing 側で `OrbeTestCase.setUp()` が走らず実環境を汚染する。
- **要点**:
  - `.swiftlint.yml` の `xctest_only_runner` ルールの対象を、`Tests/` 全体への一律適用から「`TestIsolation` が必要なターゲット（`Tests/OrbeTests/` 等）限定」へ絞り、独立純ロジックターゲットで `import Testing` を許可する。なお `scripts/ci-test-runner.py` は XCTest 専用であり Swift Testing テストを検出すると未対応エラーで失敗終了するため、Swift Testing を導入する際は同時に CI 側へ Swift Testing 実行経路を追加（または `ci-test-runner.py` を拡張）する。
  - `OrbeTestSupport` に `TestScratch` の Swift Testing 版（`ST-0007` `TestScoping` ＋ `@TaskLocal` によるケースごとの一時ディレクトリ作成、既存の外部 `/bin/sh` watchdog を共有）を併設する。
  - 共有アサーションヘルパの移行期は Swift 6.4 の `ST-0021`（`SWIFT_TESTING_XCTEST_INTEROP_MODE`）を補助に使う（`swift-tools-version: 6.0` のままでは既定が `limited` となり、Swift Testing のテストの中で呼んだ XCTest のアサート失敗がテスト失敗にならず警告止まりになるため（XCTest のテストの中の `#expect`・`Issue.record` の失敗はテスト失敗になる）、混在ヘルパを使う場合は `swift-tools-version` 引き上げまたは環境変数 `SWIFT_TESTING_XCTEST_INTEROP_MODE` の設定を行う）。
  - Swift Testing 導入済みターゲットでは、flaky 調査時に Swift 6.4 の `swift test --repeat-until fail --maximum-repetitions <N>` を活用する（CI の無条件リトライには使わない）。

## ターゲット構成と非テストの分離

- **採用**: **SwiftPM 単独構成を維持したまま、本体ロジックのライブラリ切り出しと非テストのターゲット分離を行う**。
  - `orbe-cli`・`orbe-mcp` を薄いエントリポイント（`main.swift`）＋独立ライブラリターゲット（`OrbeCliCore` / `OrbeMcpCore`）へ分離し、それぞれ軽量なユニットテストターゲットを置く。
  - `Orbe` 本体はライブラリターゲットで、アプリの実行ターゲット `orbe-app` は起動の入口 `OrbeApp.run()` を呼ぶだけ（導入済み）。Swift 6.4 既定の `swift-build` は、テストが参照する実行ターゲットを製品用とテスト用に 2 回コンパイルするが、ライブラリは 1 回で済むため。
  - 既存 `Tests/OrbeTests` にある共通テスト基盤（`OrbeTestCase`, `TestIsolation` 等）を独立したテスト支援ターゲット（例: `OrbeAppTestSupport`）へ、既存 `Tests/OrbeEditorCoreTests` に閉じている `FakeTextSurface` をエディター共通のテスト支援ターゲット（例: `OrbeEditorTestSupport`）へそれぞれ切り出す。
  - 通常テストではないアサート 0 件の画面キャプチャツール（UI の静止画・操作フローの PNG を生成する `Tests/OrbeTests/Shots/` 46 ファイル 69 件）と、環境変数ゲート付きの性能計測・ローカルでの実機試用用ウィンドウランナー（`FramePerfTests`, `Editor*PerfTests`, `EditorPresentPerfTests`, `EditorRowsTrialTests` 等）を通常テストターゲットから分離する。
- **棄却**:
  - **`Orbe` 本体を分割せずに `OrbeTests` だけを複数 `.testTarget` に分割する案**: Swift 6.4 既定の `swift-build` には独立テストターゲットを直列コンパイルする既知問題（`swiftlang/swift-build#1868`）があり、さらに `GhosttyKit`＋tree-sitter 14 文法＋`Sparkle` を含む ~112 MB のリンクがターゲット数だけ重複してビルド時間が悪化する。
  - **XcodeGen による `.xcodeproj` 導入**: SwiftPM 単独方針に反し `Package.swift` と `project.yml` の二重管理になる上、`OrbeSound` が必須とする `.unsafeFlags(["-O"], .when(configuration: .debug))` が Xcode のパッケージ依存解決と衝突する。
  - **Swift Testing `@Tag` のみによる層別実行**: `ST-0025`（`swift test --filter tag:...`）は Swift 6.5 での実装であり、現行の Swift 6.4.2 ツールチェーンには未搭載。当面の層別実行はターゲット名・スイート名規約に対する `--filter` / `--skip` 正規表現で行う。
- **要点**:
  - テストターゲットを追加する前に `OrbeAppTestSupport` を抽出し、`.swiftlint.yml` の `test_isolation_harness` 対象パスを `Orbe` に依存する全テストターゲットへ拡張して隔離の穴を防ぐ。
  - `Shots/` や `*PerfTests`・`*TrialTests` を別ターゲットへ移す際は、`scripts/preview-gallery.sh`・`preview-flows.sh`・`preview-editor-rows.sh`・`perf-editor*.sh`・`perf-terminal.sh`、`.claude/skills/visual-check/SKILL.md`、および `#filePath` / `Bundle(for:)` 相対パス参照（84 ファイル）を連動更新する。
  - SwiftPM の `.testTarget` は素の `swift test` で実行対象になるため、分離した画面キャプチャ・性能計測・長時間ファズターゲットは、既定でスキップする手段（環境変数ゲートまたは `--skip`、あるいは SwiftPM Package Traits の利用）と組み合わせる。

## 依存注入・隔離・時刻制御

- **採用**: **テスト用の外部依存ゼロの純 Swift コンストラクタ／クロージャ／プロトコル注入**を基本とする。テスト作業ディレクトリにのみ `@TaskLocal` + `TestScoping` を、プロセス全域・C コールバック境界にのみ既存の `TestIsolation`（テストごとの宣言なしに自動適用）を併用する。
- **棄却**:
  - **`pointfreeco/swift-dependencies` + `swift-clocks` 導入**: 内部実装が `@TaskLocal` のため、Orbe 本体に 157 箇所ある `Task.detached` / `DispatchQueue` / `Timer` / `NotificationCenter` および `libghostty` C コールバックを跨ぐと依存の伝播が切れ、`withEscapedDependencies` の付け忘れが実環境汚染や失敗を招く。さらに本番バイナリへ 5 パッケージ（`swift-syntax` 含む）が連鎖導入され、`NOTICE` / `licenses/` 管理とビルド負荷が増える。
  - **現行 16 個の `static var *Override` による隔離方式の全面維持**: 共有可変状態を使うためプロセス内並列実行と原理的に両立しない。また、この方式には構造上の限界があり、初回アクセス時にメモリへ固定化される `CompletionLearning.shared` のテスト間持ち越しを防げない。
- **要点（本番コード側の主な設計変更）**:
  - `SessionController.init()` と `WindowController.init()` へ、それぞれが持つ依存（永続化・設定・端末の集合・エディターサーフェスファクトリ・通知音・Updater・クロック）を注入できるようにし、起動副作用（実 PTY spawn、Sparkle 初期化、バックグラウンド PATH 走査、SQLite オープン）をコンポジションルートへ分離する。
  - `extension WindowController` に同居する業務ロジック（`WorktreePalette` 配線）および `MenuBarController` の時間・判断ロジックを独立した型へ切り出す。
  - `ControlServer` をインスタンス生成可能にし、テストごとに独立した `EventHistory` と `target` を持てるようにする（`SessionController` からの `ControlServer.shared` 直呼びも注入へ移行）。
  - `UpdaterService` / `MenuBarController` / `StatusRowView` の `UserDefaults.standard` 直参照は `AppPreferences`（`PreferenceStoring` / `SystemPreferences`）と `UpdateBackend`（`SparkleUpdateBackend` / `UpdateBackendFactory`）へ分離済み。`TestIsolation.beginCase()` が毎ケースで `InMemoryPreferences` と `FakeUpdateBackend` を差し替え、`.swiftlint.yml` の `user_defaults_seam` が `AppPreferences.swift` 以外での `UserDefaults`・`NSUserDefaults*`・`AppStorage` の直接参照を静的エラーにする。
  - `CompletionLearning`・`CompletionEngine` をインスタンス化・リセット可能にし（不可逆な `failed` 固着を廃止）、`TitleGlyphs.notoEmoji` の `static let` による固定化を `BundledResources.root` 連動へ改める。
  - エディター系の強参照静的レジストリ 4 種（`SourceControl`, `ScmAutoFetch`, `BranchPullRequest`, `PullRequestState`）および直呼びしている `RootFiles.shared` / `GitHubCache.shared` を、スコープ所有（ワークスペース／セッション寿命）へ移す。
  - クリップボードは `UntrustedLinkAlert` の `AppPasteboard.copy` 統一と、`MetalSurfaceStack` → `SurfacePlace` 経由での `MetalTextView.pasteboard` 注入により、`OrbeTests`（`AppPasteboard.current`）と `OrbeEditorEngineTests`（`EngineTestCase.makeSurfaceStack` の解放付き隔離クリップボード）の双方を隔離済み。あわせて `orbe-sound` は `TMPDIR` 優先の既定出力へ、`TestScratch` ルート生成は `mkdtemp` による原子的作成へ更新済み。残る過渡期対応として `TestIsolation.endCase()` への `NSApp.appearance` 復元と、スコープ所有へ移し終えるまでの共有キャッシュ（`GitHubCache` 等）の初期化を追加する。
  - `Date()` / `CACurrentMediaTime()` / `Timer` / `asyncAfter` 直呼び（`ScmAutoFetch`, `SidebarScrollbar`, `Renderer`, `MenuBarController`）を注入可能にする。

## 画面非表示化とヘッドレス UI テスト

- **採用**: **主ウィンドウ（`OrbeWindow`）の、key の状態・前面化・確認のシートへの応答をテストが決めるサブクラス（`OrbeWindowFake`）への差し替え＋値型によるキー入力の分離＋並べないテスト用ウィンドウ＋届け先のウィンドウを名指ししたキーの配送（`deliverKeyDown`）**。テスト用のウィンドウは並べない（OS の表示の並びに入れない。AppKit の ordered-in にしない）。マウス・ホイールのイベントを AppKit の配送でビューへ届けるテストだけが、ウィンドウを画面外へ並べるテスト支援の 1 か所（`placeOffscreen`）を通る。通常テストは `setActivationPolicy`・`NSApp.activate`・`makeKeyAndOrderFront`・`orderFrontRegardless` を呼ばず、`orderFront` を呼ぶのはこの 1 か所だけにする（除外は「静的ルール・生成物・隔離実証」の節）。
- **棄却**:
  - **`nalexn/ViewInspector`**: SwiftUI 内部構造のリフレクション依存で macOS/Xcode 更新ごとに破損しやすく、`@FocusState` が公式非サポート。さらに AppKit `NSWindow`・`NSViewRepresentable`（20 箇所）・Metal・`GhosttyKit` を検証できない。
  - **画面外ウィンドウ + `.accessory` + `makeKeyAndOrderFront` + 固定時間の待ちによる方式**: 114 件のテストで `activationPolicy` を `.prohibited ↔ .accessory` 間で往復させ、0.15〜0.6 秒の固定の待ちだけで 170 秒以上かかる。また `.titled` ウィンドウは macOS の `constrainFrameRect` で画面中央へ押し戻されてチラつく。
- **要点**:
  - key の判定は、本番コードが主ウィンドウの `isKeyWindow` と、key になった・key でなくなったときの通知（`NSWindow.didBecomeKeyNotification` / `didResignKeyNotification`）を読む形のまま変えない。`WindowController` は主ウィンドウを init の引数で受け取り、テストは key の状態を自分で決める `OrbeWindow` のサブクラス（`OrbeWindowFake`）を渡す。アプリを前面にしてウィンドウを key にする前面化（起動時・`MenuBarController`）は `OrbeWindow.bringToFront()` の 1 つの操作にまとめ、テスト用のサブクラスは呼び出された回数を記録するだけにする。`ScmAutoFetch` の `NSApp.isActive` の判定は、静的レジストリからスコープ所有への移し替えと合わせて差し替えられる形にする。以上に合わせて、実画面表示とフォーカス奪取を行っていたテスト（`SurfaceFocusTests`, `WindowControllerReportAgentTests`, `WindowControllerFacesTests`）をこのサブクラスによる非表示検証へ書き換える。
  - 画面と前面の隔離（`ScreenIsolation`）: `OrbeTestCase` が、テスト 1 件の間の画面と前面の状態の変化を検出してそのテストを失敗させ、終わりにアクティベーションポリシーを戻し、アプリを前面から降ろし、テストが残したディスプレイの範囲と重なるウィンドウを下ろす（`orderOut`）。検出する条件と届かない範囲は `ScreenIsolation` の説明が持つ。画面に出す実機試用ランナー・性能計測のクラスは、`presentsOnScreen` を宣言して対象から外れる。
  - `Tests/OrbeTestSupport/SyntheticInput.swift` は `CGEventSource(stateID: .privateState)` でテスト専用の入力源 `SyntheticInput.source` を生成する。
  - `Tests/OrbeTests/TestIsolation.swift` の `CursorVisibility.pinShown()` は、テストプロセス内だけで `+[NSCursor _isHidden]` の戻り値を `false` に固定する。`TestIsolationTests` がメソッドの存在と戻り値を検証する。`NSCursor.unhide()` は利用者のポインタに影響し、他のアプリによる非表示も解除できない。
  - 画面のモデルのキーの入口（`WorktreePaletteFieldKeys`）は、`SwiftUI.KeyPress`（テストから作れない）ではなく値 `KeyInput`（キーと、⌘⌥⌃⇧ に絞った修飾と、リピートかどうか）を受ける。ビューは `KeyPress` を `KeyInput` へ変換して渡すだけにする。矢印キーに付く numericPad・function のフラグと CapsLock は、値を作る所（`KeyInput` の初期化子）で落とす。
    - 画面のモデルのキーの入口を通さず、`KeyPress` を受けてモデルの名前付きの操作を呼ぶビュー（`WorktreePaletteCardKeys`・`PaletteCard` の入力欄など）は、`KeyPress` のまま扱う。そのビューの中に残るキーの判断（画面の状態による分岐、修飾による操作の分け方）は値のテストに載らないので、ウィンドウのテストで確かめる。そのビューが、修飾が無いことを判定するときは、`KeyInput` へ変換して読む（修飾を絞る所を 1 か所に保つ）。
    - モデルの状態とコールバックで表せるキーの判断は、ウィンドウを作らない値のテスト（`WorktreePaletteFieldKeyTests`）で確かめる。本物の入力欄での結果・`onSubmit`・フォーカス・クリック・スクロール・ビューの `.onChange` の配線・`NSEvent` が `KeyPress` を経て `KeyInput` になる変換（矢印キーのフラグ・CapsLock・リピート）は、ウィンドウのテストで確かめる。これは、値には SwiftUI が変換した後の姿しか載らず、握ったキー（入口が `.handled` を返したキー）が入力欄へ届かないこと・流したキー（`.ignored`）が届くことは、SwiftUI の配送が決めるためである。
    - 値のテストは、送るキーの 1 打ごとに入口の戻り値を確かめる。これは、ウィンドウが無いと、握るべきキーを流しても結果が変わらないためである。
  - 実画面中央／左下にウィンドウを出していたクラス（`WindowControllerPaletteKeyTests`, `WorkspaceCreateCaretTests`, `SidebarScrollbarTests`）から不要な前面化を外し、テストの種類ごとに次の形へ移行する。
    - `WindowController` を載せるテスト（`WindowControllerPaletteKeyTests`・`WorkspaceCreateCaretTests`）: 主ウィンドウを並べず、キーを `deliverKeyDown` で主ウィンドウへ届ける。key の状態や前面化を扱うテストは、`WindowController(window:)` に `OrbeWindowFake` を渡す。
    - `WindowController` を介さず、部品だけを載せるテスト: 並べないウィンドウに載せる。ビューを載せるために足場が作ったウィンドウは、足場が `OrbeTestCase` に預け（`holdUntilTestEnds`）、テスト 1 件の終わり（画面と前面の隔離の確認の後）まで持たせる。エディターの面と、ポインタの位置を読む部品（一覧 `RowListView`・器 `GroupFacesView`・テキスト面）は `OrbeWindowFake`（`hostEditor` など）に載せる。ポインタの位置は、テストが `OrbeWindowFake.pointer` で決める（既定はウィンドウの外）。`pointer` は送ったマウスのイベントでは動かないので、ポインタの位置に依る結果を確かめるテストは、送るイベントの位置に合わせて `pointer` も置く。主ウィンドウの `OrbeWindow.sendEvent` は、日本語入力の変換中に届いたキーを入力欄へ直に渡す。テストのキーも本番と同じくこれを通すテスト（パレットの部品。`PaletteCardWindowTestCase.host`）は、`OrbeWindow` に載せる。それ以外の部品は素の `NSWindow` に載せる。キーをウィンドウの配送で届けるテストは `deliverKeyDown` を使う。ビューのメソッド（`keyDown(with:)` など）を直接呼んでキーを渡すテストは、直接呼ぶままでよい。
    - マウス・ホイールのイベントを AppKit の配送で届けるテスト（`SidebarScrollbarTests` など）: タイトルバーの無いウィンドウに載せ、`placeOffscreen` を通る。ホイールでスクロールさせるテストは `OrbeWindowFake` に載せる（`OrbeWindow` のサブクラスなので、`OrbeWindow` が要る部品にもそのまま使える）。
  - 確認のシートは、本番コードが `NSAlert.beginSheetModal(for:)` で自分のウィンドウに出す形のまま変えない。`NSAlert` はウィンドウの公開のシートの API（`beginSheet`・`beginCriticalSheet`）を通るので、`OrbeWindowFake` がこの API を上書きし、シートを画面に出さずに応答待ちとして持つ。テストは `attachedSheet` で確認が出たことを読み、`endSheet(_:returnCode:)` で応答する。主ウィンドウに確認を出すテストは、`WindowController(window:)` に `OrbeWindowFake` を渡す。
  - `EditorPaneViewTests+TabClose` / `+Sidebar` / `EditorSearchTests+Ground` / `EditorLineMarksTests` の画素座標と RGB 値のハードコード（`c.x - 8` の位置での輝度差判定等）を廃止し、モデル状態・レイアウト矩形・`firstResponder`・アクセシビリティ要素で検証する。
  - 条件待ちには `Tests/OrbeTestSupport/RunLoopWait.swift` の `waitUntil`・`pumpMain(until:)` を使う。メインスレッドを停止したまま待つ場合や別のスレッドから待つ場合は `sleepUntil` を使う。アプリモーダルの表示中など、既定以外のランループのモードで待つ場合は `mode` を指定する。
  - SwiftUI の操作後に呼ぶ `flush` は、メインキューに投入済みの処理を実行し、レイアウトで SwiftUI を 1 回更新する。直後に検証できるのは、同じホスト内でこの更新までに届く結果に限る。新たに表示したビューへのフォーカス移動は条件の成立を待つ。
  - 検索・ソース管理・PR のパネルでは、フォーカスを移す各経路が実行時にフォーカス要求の有無を確認する。フォーカスを奪わないことは、パネルの配置など要求が発生し得る処理の後に、要求が残っていないこととフォーカスの宛先で検証する。この前提をアサーションの失敗文言に書く。SwiftUI によるフォーカスの再適用など、要求を経ずに移動し、完了を観測できない場合は `holds(for:)` を使う。

## 重い依存を使うテストの高速化と既存テストの刷新

- **採用**: **重い依存を使うテストを「Fake によるユニットテスト化」と「実物テンプレート再利用による厳選した統合テスト」の二段へ振り分け、価値の薄いテスト・重複テスト・実装に密結合したテストは、振る舞いを担保し直した上で削除・置換する**。
- **棄却**:
  - **全 4,447 テストを現行構成のまま残してハードウェア増強や並列度だけで短縮を図る案**: 固定待ち 250 秒超・不要な `WindowController()` 523 回・オンディスク SQLite 516 回・実 git 386 回・三重重複・実装との脆い結合が温存され、CI コストと保守負債が肥大し続ける。
- **要点**:
  - **オンディスク SQLite のインメモリ化**: DB を持つ保存層に `SQLiteDatabase.memory()` 用の標準ファクトリを追加し、DB そのものを確かめないテストから毎回のディスク DB 作成・`quick_check`・スキーマ比較を外す。ディスク SQLite は永続化・マイグレーション層（`StateDatabaseTests` 等）に絞る。
  - **実 `git` と FSEvents の削減・テンプレート再利用**: `GitRunner` / `GitRepo` / `GitHubCLI` / `RepoWatcher` の上位利用側（`WorktreeRepoFacts`, `WorktreePaletteDataProvider`, `WorktreeCleaner`, `EditorDiff`, `SourceControl`, `ScmPanel` 等）にプロトコル／クロージャ抽象を入れ、業務ロジックを Fake でユニットテスト化する。実 git 統合テストの足場は、プロセスで 1 回だけ実 git で作ったテンプレート（`GitFixtureTemplate`。書き込み権限を外しておく）を `FileManager.copyItem` で複製し、index を作業ツリーに合わせて使う（基本形は `TempGitRepo`。origin と clone の組は、複製の後に `git remote set-url` で origin の場所を直す）。また、1 テスト 50 コミット（`SourceControlPaneTests+Layers`）を根絶する。git の処理を途中で止めておき、テストが先へ進めさせる偽スクリプト（filter・hook・upload-pack のラッパー）は、固定の `sleep` で待たず、テストが合図を送るまで待つ（hook と filter は `GitHangFixture` の待ちを使い、upload-pack のラッパーは、テストが合図のディレクトリを消すまで待つ）。
  - `RootFilesTests.Recorder.settles(counting:)` は `waitUntil` の中で `holds(for: BatchDebounce.maximumDelay * 2)` を使う。ファイル監視の通知件数が最大遅延の 2 倍の間変わらなければ、通知が出尽くしたと判定する。
  - `EditorDocumentBackgroundTests` は、次の打鍵後に直前の行差分が反映される場面を最大 40 回の試行で 3 回確認する。成立回数が不足すればテストは失敗する。
  - **エディター層の契約完成と非描画層の分離**: `TextSurface` プロトコルへ必要な読み取り契約を補完し、`FakeTextSurface` を `OrbeEditorTestSupport` で共有、`EditorDiffSource` の Fake を用意する。これにより `OrbeTests` 25 ファイルの `OrbeEditorEngine` 直ダウンキャスト・72 箇所の実 `MetalTextSurface` 生成・86 件の `EditorDiffTests` 実 git/FSEvents 依存を解消する。さらに `OrbeEditorEngine` の編集・選択・IME・複数カーソル状態を Metal / `RenderThread` 非依存層へ分離し、`EngineTestCase.open` の既定を「構文解析なし・ディスク書込なし」に変え、`SurfaceMultiCursorVSCodeTests`（87 回）や `SurfaceInputMethodTests+NSTextView`（45 回）での毎回の `NSWindow` 生成を廃止する。
  - **CLI / MCP・PTY・JS エンジンの軽量化**: `orbe-cli`・`orbe-mcp` のライブラリ化により、90 メソッドの大半（特に `OrbeMcpProcessTests` でのツール定義と引数バリデーション）をインプロセスユニットテストへ移設し、テスト側の待機ポーリング内で毎回 `orbe-mcp` プロセスを起動する実装も解消する。実バイナリ起動は代表的な疎通確認のみ残す。`TtyDumpTab`（実 PTY + `python3`）はスイート単位で再利用して起動回数を 32 回から数回へ削減する。`CompletionEngineTests` は手書き `EngineHarness` を廃して `CompletionEngine` 本体へ接続し、`JSContext`（1.3 MB バンドル）をスイートで 1 回だけ初期化する。
  - **ファズと重い純ユニットテストの二段分離**: 乱数で大量の手を実行するテストと長い段落の組版のテスト（`SurfaceFuzzTests`・`SurfaceZonesTests+Fuzz`・`PullRequestStateTests+ReviewOrder`・`EditorDiffTests+Transitions`・`SyntaxLayersTests+RandomEdits`・`ZoneTextLayoutTests`）は、いつも走る小さい段と、PR の CI だけが飛ばす全部の段（長時間ファズ。テストの名前の末尾が `AtFullScale`）に分けてある。main と手元では、両方の段が走る。PR の CI は、`build-test` のジョブで `ORBE_SKIP_LONG_FUZZ=1` を立てて飛ばす。手元で全部の段だけを回すときは `swift test --filter AtFullScale`、飛ばして回すときは `ORBE_SKIP_LONG_FUZZ=1 swift test …`。長時間ファズは、いまは `build-test` のジョブの中で回している。「CI 構成と実行時間プロファイリング」の `long-fuzz` のジョブへは、CI のジョブを PR 用と `main`・定期用に分けるときに移す。小さい段でも数秒かかるテストが在る（`SyntaxLayersTests`・`EditorDiffTests`・`ZoneTextLayoutTests` の長い段落）。
  - **本番の値を書き写した確認の整理と未カバー領域の補完**: 本番の定数・文言・行 index をテストに書き写した行（`SettingsRegistryTests`, `SettingsPalette*` など）と、単独実行不可の順序依存（`TestIsolationTests.testCaseDirIsFreshForEachTest`）を整理する。あわせて未カバー領域（絵文字フォントの設定から chrome のフォント解決への反映（`TitleGlyphs.notoEmoji` の固定化を改めた後）、`MenuBarController` 判断部、`CompletionEngine` 実体、`SoundPlayer` フォールバック、`UpdaterService` 状態遷移、`SurfaceView` 検索/スクロール/補完、`WorktreePaletteDataProvider+Clean`）を補完する。

## 静的ルール・生成物・隔離実証

- **採用**: **SwiftLint カスタムルール拡張**＋**`.app` 静的検査テスト／スクリプト**＋**`scripts/verify-test-isolation.sh` の Swift Testing 対応および定期 CI 編入**。
- **棄却**:
  - **レビューや口頭約束だけでテスト品質を維持する運用**: AI が大量にテストを書く開発体制では、機械的ゲートがない規律は数 PR で形骸化する（実際に `OrbeTests` 25 ファイルで `editor_engine_composition_seam` と同等の境界が破られていた）。
- **要点**:
  - `OrbeTests` のビルド時に `DesignTokensCatalogPlugin` が依存先の定義ファイルを収集し、`DesignTokensCatalogGenerator` が `DesignTokensCatalog.generated.swift` をビルド出力先に生成する。定義の抽出とカタログの生成は `DesignTokensCatalogCore` が担う。
  - PR の `build-test` で `DesignTokensSyncTests` が `Theme` の 8 ドメインと `docs/design/tokens.json` のキーと値を双方向に検証する。定義ファイルの判定、宣言の抽出、JSON の書式も同じテストクラスで検証する。
  - SwiftLint の `design_tokens_location_seam` は `Theme` のトークンの拡張先をカタログの対象ファイルに限定する。`lint-format` は `Sources/`・`Packages/`・`Tests/`・`Plugins/`・`Tools/` を検査し、`swift format` は `Package.swift` も検査する。
  - `.swiftlint.yml` のカスタムルール
    - `system_beep_seam` は `Sources/` と `Tests/` で `NSSound`・`NSBeep`・Audio Services の警告音とシステム音の再生を検出する。`SystemBeep.swift` のみ対象外とする。
    - `external_open_seam` は `Sources/` と `Tests/` で外部起動につながる記述を検出する。`ExternalOpener.swift`・`DefaultBrowser.swift`・`FinderReveal.swift` と、端末ホストを起動する独立した実行ファイル `orbe-terminal-host-launcher` は対象外とする。
      - `NSWorkspace.shared` の参照（別名への代入を含む）と `NSWorkspace` の生成・拡張。型注釈が `NSWorkspace` または `AppKit.NSWorkspace` の場合は、初期値や引数の既定値に指定した `.shared`・`.init()` も検出する。`NSWorkspace.shared` からの参照は `accessibilityDisplayShouldReduceMotion`・`frontmostApplication`・`icon(forFile:)`・`notificationCenter`・`runningApplications`・`urlForApplication` のみ許可する。
      - `LSOpen*` の呼び出しと SwiftUI の `@Environment(\.openURL)`・`Environment(\.openURL)`。
      - `Link(...)`・`Link.init(...)` のうち、先頭引数にラベルがない呼び出し、または先頭引数が `destination:` の呼び出し。`SwiftUI.Link` も同様に検出する。
    - 通常テストでの画面前面化・フォーカス奪取禁止（`setActivationPolicy`, `NSApp.activate`, `NSApplication.shared.activate`, `makeKeyAndOrderFront`, `orderFront`, `orderFrontRegardless` と、ウィンドウを並べる API（`orderBack`, `order(_:relativeTo:)`, `setIsVisible`, `showWindow`）を `Tests/` の全体で error にする）。除外するのは、ウィンドウを画面外へ並べるテスト支援のファイル（`OffscreenWindowPlacement.swift`）と、違反の後にアクティベーションポリシーを戻す隔離のファイル（`ScreenIsolation.swift`）と、画面に出す実機試用ランナー・性能計測のファイル（`EditorRowsTrialTests`・`EditorPresentPerfTests`）。実機試用ランナー・性能計測は、別ターゲットへ分離するまでの間、ファイル名で除外する。隔離がポリシーを戻すことを確かめるテスト（`ScreenIsolationTests`）は、ポリシーを変える 1 行だけを行単位で無効化する。別のルールが、`presentsOnScreen` の宣言を、基底クラスと、画面に出すクラスのファイルの外で error にする。
    - `test_no_fixed_wait` は `Thread.sleep`・`Task.sleep`・`Clock.sleep`、C のスリープ関数、ランループの実行・入力待ち、`runShownWindow(for:)`、`asyncAfter` を検出する。対象外は `Tests/` 内の `OrbeTestSupport/RunLoopWait.swift`、`OrbeFakeACP/`、`OrbeTests/Shots/`、`*PerfTests.swift`、`OrbeTests/EditorPerfTestSupport.swift`、`OrbeTests/EditorRowsTrialTests.swift`。`*PerfTests` と `EditorRowsTrialTests` は `+` で分割したファイルも対象外とする。
    - `test_no_negative_wait` は `waitUntil`・`sleepUntil` の不成立を期待するアサーションと `isInverted` を検出する。タイムアウト時の戻り値を検証する `RunLoopWaitTests.swift` だけを除く。
    - `test_holds_allowlist` と `test_pump_main_once_allowlist` は、それぞれ `holds(for:)` と `pumpMainOnce()` の許可ファイルを `excluded` に理由別に列挙する。許可はこの一覧で管理し、インラインで無効化しない。
    - `test_cgevent_source` は試用・性能計測を含む `Tests/` 全体に除外なしで適用する。入力源を取る `CGEvent`・`CGEvent.init` と、キー・マウス・スクロールの引数ラベルを持つ `.init` には `SyntheticInput.source` を直接指定する。
    - 環境変数の配列を直接書き換える呼び出し（`setenv`, `unsetenv`, `putenv`）の禁止（`Sources/` と `Tests/` の全体で error にする。除外するのは、libghostty の初期化より前に環境変数を決めるアプリの起動処理 `Sources/Orbe/App/OrbeApp.swift` だけ。テストは `TestEnvironment.set` を使う）。
    - `UserDefaults`・`NSUserDefaults*`・`AppStorage` の直接参照禁止（`user_defaults_seam`、`Sources/` と `Tests/` の全体で error にし、`Sources/Orbe/Core/AppPreferences.swift` のみ除外。導入済み）。
    - `Tests/OrbeTests/` からの `import OrbeEditorEngine` 禁止（本番の `editor_engine_composition_seam` と同じ境界をテスト側にも張る）。
    - `xctest_only_runner` の対象を `TestIsolation` が必要なターゲット限定に絞り（同時に `scripts/ci-test-runner.py` の拡張または CI への Swift Testing 実行経路追加を行う）、`test_isolation_harness` を `Orbe` 依存の全テストターゲットへ拡張。
  - 生成物検査（`main` / 定期 CI）: `scripts/build-app.sh -c release` で dev/release 各チャネルの `.app` を生成し、`codesign --verify --deep --strict` でのチェックと `PlistBuddy` での項目確認（`CFBundleIdentifier`, `CFBundleShortVersionString`, `CFBundleVersion`, `OrbeBuildID`）を行う。あわせて、同梱物の存在（`orb`, `orbe-report`, `orbe-request`, `orbe-mcp`, `Contents/Helpers/OrbeTerminalHost.app`, `Contents/Helpers/orbe-terminal-host-launcher`, `Sparkle.framework`, `TreeSitter*.bundle` 16 個, `Orbe_OrbeEditorCore.bundle`, `ghostty`/`terminfo`, フォント, `agent-plugin`）と L10n の日英網羅を検証する。
  - `scripts/verify-test-isolation.sh`: `UserDefaults` のテスト実行バイナリ用ドメインのうち `xctest.plist` と `com.apple.dt.xctest.tool.plist` は監視対象へ追加済み。Swift Testing 導入時に `swiftpm-testing-helper` の plist 監視と、実行本数判定の Swift Testing（`Test run with N tests`）対応を追加する。

## CI 構成と実行時間プロファイリング

- **採用**: **PR と `main`/定期の 2 段階ワークフロー（`.github/workflows/ci.yml` ＋ 定期/main ジョブ）**、**依存ダウンロード物（`checkouts` + `artifacts` / SwiftPM キャッシュ）に絞った `actions/cache@v6`**、および **所要時間プロファイリング（XCTest は `swift test` の出力を `scripts/test-timing.py` で集計、Swift Testing は `--event-stream-output-path`）**。見た目の自動 VRT は置かず、既存の `visual-check`（`Shots/`）を運用維持する。
- **棄却**:
  - **`.build` ディレクトリ丸ごとの `actions/cache`**: Orbe の `.build` 実測は 6.5 GB（`.build/out` 単体 2.4 GB、`index-build` 1.6 GB）。GitHub Actions のキャッシュ上限は既定でリポジトリ合計 10 GB（LRU 自動削除。引き上げた超過分は課金）のため複数 PR でスラッシングし、さらに `actions/checkout` の `mtime` リセットでインクリメンタルビルドが無効化されやすい。
  - **`pointfreeco/swift-snapshot-testing` による自動 VRT**: [テストアーキテクチャ](test-architecture.md) で自動 VRT を対象外とし、既存の `visual-check` を継続する方針のため不要。将来 VRT を導入する場合も、次の点に注意する。`swift-snapshot-testing` は `Package.swift` 解決時に `swift-syntax` を引き込む。また `InlineSnapshotTesting` を誤ってリンクすると、非マクロターゲットが `swift-syntax` に依存することになり、SwiftPM はパッケージグラフ全体で `swift-syntax` のプリビルドを使わず、ソースからフルビルドする。加えて、macOS の 1x 固定・`NSHostingView` ラップ・確定的待機は結局自前実装になる（既存 `SnapshotTestSupport.swift` 拡張＋Swift Testing `Attachment` のゼロ依存構成が第一候補）。
  - **PR での全種直列実行（現行 `ci.yml`）**: `macos-26` 標準ランナーは 3 vCPU / 7 GB RAM であり、単一ジョブ直列実行が 60 分タイムアウト設定を強いる原因になっている。
- **要点**:
  - ジョブ構成（`lint-format` は `ubuntu-24.04`、ほかは `macos-26`）:
    - PR 必須: `lint-format` / `fast-tests`（独立ライブラリ群・ユニット・永続化・制御プロトコル契約・ヘッドレス UI） / `integration-tests`（厳選した実プロセス・実 git・実 PTY・オフスクリーン Metal 描画）。
    - `main` push / 夜間定期: 上記に加え `artifacts`（`build-app.sh` ＋ `.app` 静的検査）/ `long-fuzz`（長時間ファズ）/ `isolation-verify`（`verify-test-isolation.sh`）。
  - キャッシュとビルド最適化（導入済み）: `build-test` では `actions/cache@v6` を 2 ステップに分け、`~/Library/Caches/org.swift.swiftpm/repositories` を `hashFiles('Package.resolved')` キー（`restore-keys` あり）で、`~/Library/Caches/org.swift.swiftpm/artifacts` を `hashFiles('Package.resolved', 'Package.swift')` キー（`restore-keys` なし、旧バイナリの単調蓄積を防止）で保持し、`swift build --build-tests --disable-index-store --only-use-versions-from-resolved-file` でインデックス生成とリモート探索を抑止する。テストステップは単一 `macos-26` ランナー内で `scripts/ci-test.sh`（実体 `scripts/ci-test-runner.py`）が `(bundle, target)` 分離の動的チャンクを既定 2 並列の `xctest` で実行し、`lint-format`（`ubuntu-24.04`）では `scripts/test_*.py` の単体テストを毎回実行する。そのうち `test_swap_app.py` は、入れ替えのテストが macOS でしか動かないので、`build-test` でも実行する。
  - XCTest の所要時間は、`scripts/ci-test.sh` が連結した `swift-test.log` と `wall_seconds` 出力を `scripts/test-timing.py --wall-seconds` へ渡して集計し、実経過時間とチャンク延べ実時間を併記してジョブの要約に出す（テストログ未生成時は集計をスキップする）。Swift Testing を導入したターゲットは、`--event-stream-output-path` で結果を出力する。遅いテストの上位を見て、再肥大化を防ぐ。

## 落とし穴

- **CI の短い待機時間**は指定値を超えやすい。`macos-26` では、5 ms 指定のランループ待機の中央値は 20〜40 ms、1 ms 指定のスリープは 3〜13 ms。反復する待機は `ControlWire` の `CFFileDescriptor` のようなランループ入力源やキューからの通知で解除する。
- **利用者の実入力**がテストに影響する。入力源が `nil` の `CGEvent` は、利用者のスクロール直後にスクロール量が 0 になる場合がある。打鍵でポインタが自動的に隠れると、SwiftUI がホバーを無視する場合がある。
- **`holds(for:)` の監視時間**が短すぎると、Git や子プロセスの実行など遅延定数のない処理では、高負荷の CI で完了が監視終了後になり、不具合を見逃す。`GroupFacesViewTests` はフェード終了前の表示を検証するため `Theme.Motion.base / 6` に制限する。メインスレッドの遅延で確認がフェード終了後になると、正常でも失敗し得る。

- **Swift Testing は `XCTestObservationCenter` を通らず別プロセスで走る**: `Tests/OrbeTests` 内に `@Test` を 1 本でも書くと、`swiftpm-testing-helper` が `OrbeTestCase.setUp()` を通らず起動し、実 state dir・実 ghostty 設定・実スピーカーへ直結する。Swift Testing は独立ライブラリテストターゲットに厳格分離する。
- **`ST-0025`（タグフィルタ）は Swift 6.4.2 に未搭載**: `swift test --filter tag:...` は Swift 6.5 機能のため、現行環境ではターゲット名・スイート名規約の `--filter` / `--skip` を使う。
- **`ST-0021` の相互運用モード既定値**: `Package.swift` が `swift-tools-version: 6.0` の間は `limited` 扱いとなり、Swift Testing のテストの中で呼んだ XCTest のアサート失敗がエラーにならず警告になる（XCTest のテストの中の `#expect`・`Issue.record` の失敗はエラーになる）。共有ヘルパの混在を避けるか、環境変数 `SWIFT_TESTING_XCTEST_INTEROP_MODE` や `swift-tools-version` で `complete` 以上を明示設定する。
- **環境変数はプロセスに 1 つ**: `TestEnvironment.set` の差し替えは、同じプロセスで並列に走るほかのテストにも見え、並列に呼ぶと戻す先も混ざる。並列実行するターゲットでは環境変数を変えず、子プロセス環境の設定は、`Process.environment` に明示的な辞書を渡す方法のみで行う。
- **`@TaskLocal` は AppKit・GCD・`libghostty` C コールバックで伝播が切れる**: `@TaskLocal` は構造化並行処理内の `TestScratch.caseDir` 等に限定し、UI や C コールバックを跨ぐ依存はコンストラクタ注入（インスタンス保持）で渡す。
- **`@MainActor` テストは再入（reentrancy）する**: Swift Testing で `@MainActor` を付けても、`await` 境界で別テストがメインスレッドに割り込む。プロセス共有の AppKit 状態に触るスイートには `@Suite(.serialized)` を必須とし、Swift Concurrency 協調プール上で `RunLoop.current.run` で長時間ブロックしない。
- **`swift-build#1868` による独立テストターゲットの直列コンパイル**: Swift 6.4 既定の `swift-build` は独立した `.testTarget` を直列コンパイルする。本体モジュールを小さく切り出さずにテストターゲットだけ細分化すると、重複リンクと直列コンパイルでビルド時間が悪化する。
- **GitHub Actions `macos-26` の仮想 GPU（Apple Paravirtual device）と `backingScaleFactor`**: 実機 Apple Silicon と GPU 機能・フォント平滑化・解像度（1x vs 2x）が異なる。Metal デバイス不在環境（サンドボックス等）や仮想 GPU 差異に備え、編集・選択・IME 等の非描画テストは Metal 非依存層へ分離する。
- **AppKit のウィンドウ・ローカルイベント監視の罠**:
  - `.titled` ウィンドウは画面外座標を指定しても `constrainFrameRect` で画面内へ押し戻される（このため、画面外へ並べるテスト支援の `placeOffscreen` は、タイトルバーのあるウィンドウを渡されると、並べる前にテストを失敗させる。画面外表示が要る画面キャプチャツール等では borderless ウィンドウを使う）。
  - 本物のシートが出ている間、AppKit は親のウィンドウを画面の中へ動かす。親を画面外へ置いても、タイトルバーの無いウィンドウにしても、この動きは止まらず、シートのウィンドウはディスプレイの範囲と重なる。確認のシートを出すコードを通るテストは、面を `OrbeWindowFake` に載せ、`WindowController` には `OrbeWindowFake` を渡す。
  - AppKit の `NSScrollView` は、どの画面にも載っていない（`screen` が nil の）ウィンドウでは、ホイールでスクロールしない（macOS 26 で実測。SwiftUI の `ScrollView` の裏も、素の `NSScrollView` も同じ）。画面外へ並べたウィンドウもこれに当たるので、`OrbeWindowFake` は、並べられているのにどの画面にも載っていない間だけ、主ディスプレイに載っていると答える。
  - 並んでいないウィンドウのビューへ、AppKit はマウスのイベントを配らない。ビューのメソッド（`mouseDown` など）を直接呼べば AppKit のビューには届くが、SwiftUI のジェスチャは反応しない。
  - `NSApp.sendEvent` で送った keyDown は、並んでいないウィンドウにも key になれないウィンドウにも届かない。テストのウィンドウはどちらかに当たる。ウィンドウの `sendEvent` へ渡した keyDown は、並んでいないウィンドウでも first responder に届くので、キーはウィンドウを名指しして届ける（`deliverKeyDown`）。
  - key になれるウィンドウは、非アクティブなアプリでは最初のクリックがウィンドウの有効化に使われ、ビューへ届かない。
  - macOS 26 の SwiftUI は、非アクティブなアプリの key でないウィンドウがクリックされると、そのウィンドウが key になれなくても有効化のクリックとみなす。このとき `NSHostingView` の `acceptsFirstMouse` が false なら、クリックをジェスチャへ渡さない（macOS 27 は渡す）。ウィンドウに key と答えさせても（`isKeyWindow` の上書き）、`window.sendEvent` で送っても、クリックは渡らない。`NSHostingView` を本番コードの部品（`EditorPaneView`）が内側で作るのでサブクラスも `allowsWindowActivationEvents` も差し込めず、`placeOffscreen` は並べている間だけ `NSView.acceptsFirstMouse` の実装を true を返すものに入れ替える。
  - `NSWindow` は既定で `isReleasedWhenClosed == true` のため、ARC 下で `close()` を呼ぶと二重解放クラッシュする。テストのウィンドウは並べないので閉じる操作は要らず（画面外へ並べたウィンドウは `placeOffscreen` が下ろす）、足場が持つ参照を手放せば解放される。
  - `NSEvent.addLocalMonitorForEvents` は解除漏れがあると後続の全テストの入力を奪うため、`deinit` / `tearDown` で必ず `removeMonitor` する。ローカルモニタは `NSApp.sendEvent` の中で呼ばれ、`window.sendEvent` やビューのメソッドの直接呼び出しでは呼ばれない。
