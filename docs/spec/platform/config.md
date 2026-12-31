---
title: 設定
description: キュレート既定 → user 設定 → GUI 生成 conf の後勝ち 3 層読み込みと、テーマ（Auto/Dark/Light 外観スイッチ）によるライト/ダーク決定、ジョブの既定の設定
updated: 2026-12-31
---

# 設定

ghostty の conf をどう読み、GUI の設定変更をどう端末へ届けるかの層構成。Orbe が良い既定を焼き込みつつ、user の `~/.config/ghostty` を尊重し、GUI からの変更を最優先で効かせる——この優先順位を「後勝ちの 3 層」で表現する。

## 3 層読み込み

`Config.load()` が 3 層を後勝ちで読む。

1. **キュレート既定** `app/orbe-defaults.conf`（バンドル同梱。同梱物が無いとき〔`.app` の外で動くテスト〕は読まない）
2. **user の `~/.config/ghostty`**
3. **`StateDir.base()/gui.conf`**（存在時のみ）

後勝ちなので user が既定を上書きし、GUI 生成 conf が user 設定にも勝つ。user の `~/.config/ghostty` は一切書き換えない。層 2 はテスト用に単一ファイルへ差し替える seam を持つ（差し替えると ghostty 既定の探索——XDG と application support の両脚——は行わない）。

## 層 1（キュレート既定）

持つのは端末テーマ・フォントチェーン・背景不透明度/ブラー・パディング・カーソル・シェル統合・Option の Alt 扱い・端末アプリからのクリップボード読み取り可否・選択と中クリックのクリップボード挙動の既定。うち意図が値に宿るもの:

- **`theme = light:OrbeLight,dark:OrbeDark`** … 自前 named theme 2 枚。`app/themes/` の実体は識別色 SSOT（`DesignSystem/OrbePalette.swift`）から生成・コミットされ、`swift test` が ANSI ink スロットの WCAG AA と SSOT 再生成の drift を検証し、さらに層 1 と gui.conf の `theme =` 行からテーマ名をパースして `app/themes/<name>` の実在を照合する——テーマ名は層 1・gui.conf・テーマファイル名・`build-app.sh` の 4 箇所に独立して埋まり、解決に失敗しても ghostty は診断を積むだけで既定色のまま起動してしまうため。
- **本文等幅チェーンは JetBrainsMono Nerd Font の 1 本だけ**（プライマリ・4 スタイル同梱で bold/italic も設計字形）。`font-family` 行の face は fallback=false で挿さり、presentation を無視してグリフ有無だけで奪うため、広カバレッジのフォントを足すと絵文字を白黒字形で取り、記号の解決先も全角字形のフォントから欧文の半角字形へすり替わる。広カバレッジの JuliaMono（v0.63.2）は `font-family` に入れず、**起動時の `.process` 登録だけで discovery の候補**として効かせる——JetBrains に無い記号（数学記号・多言語等）の受け皿。discovery で引けるのは SVG テーブルを持たない版だけ（カラーフォント判定は text 用途で拒否され、登録が無言で無効化する）で、`swift test` が同梱 TTF の非カラー判定を固定する。これら同梱 TTF（絵文字用含む）は起動時（フォント解決より前）にプロセス登録する（同梱物が無いときは登録しない）——登録しないと `font-codepoint-map` がファミリ名を解決できず、委譲が無言で外れて見た目だけが元へ戻る。
- **日本語コードポイント範囲を `Hiragino Sans W3` へ固定する `font-codepoint-map`** … CJK フォールバックが起動文脈の優先言語に依存して中華字形になるのを防ぐ。解決順の最上位で名前解決するため、プライマリ等幅に不干渉。ウェイトを W3 と明示するのは、ファミリ名だけだと極細の W0 まで全マッチするため。UI 言語切替はプロセスのロケールに触れない（[localization](localization.md)）ので、この固定は日英どちらでも不変。部首補助・囲み CJK・CJK 互換も同じ行に入れるのはサイズでなく決定論化のため——同梱チェーンがほぼ持たず、discovery か「先に画面へ出た方の map face」に落ちて実行ごとに書体が変わりうる（効くのは Hiragino が実際に持つ範囲だけで、持たない分は従来の解決順へ落ちる）。ただし **VS16 付きの絵文字表現を持つ点（`〰〽㊗㊙`）は範囲から切り欠く**——map の override は presentation 判定より先に確定し、検証も presentation を問わないため、モノクロ face で固定されて絵文字表現が置換文字に落ちるため。
- **囲み英数字と記号の一部を `Hiragino Sans W3` へ委譲する `font-codepoint-map`**（日本語固定とは別行・同一ファミリ）… これらは East Asian Width が Ambiguous/Neutral で 1 セル幅に落ち、欧文等幅の小さい字形が出て周囲の日本語に対し極端に小さく見える。日本語フォントで描けば正円・同書体で揃う。委譲しないと discovery が解き、monospace 優先の Score で登録済み JuliaMono（半角字形）が勝ちやすく環境依存にもなるため、map で環境非依存に固定する意味もある。対象は **libghostty がシンボルと見なすブロックに限る**——そこだけがグリフ制約でセル内に収まり、外（`※`・`●■▲`・`⌘`）は制約が掛からず全角字形が隣セルへはみ出す。**VS16 でカラー絵文字になる点（`Ⓜ⚠☁` 等）も外す**——理由は上の切り欠きと同じで、モノクロ固定により絵文字表現が置換文字に落ちる。この 2 条件でレンジが飛び地に割れており、絵文字由来の穴を埋めると無言で壊れるので `swift test` が両方を検証する。全角字形を 1 セル幅で描くため、前後のセルの中身によって制約枠が 1↔2 セルに変わり描画サイズが動く。
- 背景不透明度は既定でわずかに透ける（設定パレットの既定と対称。GUI 未介入でも初期から透過）、`background-blur` も既定 ON。
- **`shell-integration-features = no-cursor,no-title,no-path`** … cursor はプロンプトでの bar 上書きを止めブロックを効かせ、title は自動タイトル送出を止めてタブ名を chrome の precedence へ委ねる（→ [chrome](../chrome/chrome.md)）。path は GUI 本体のディレクトリを PATH に足すのを止め、大文字小文字を区別しないファイルシステムで `orbe` が GUI 本体 `Orbe` に解決されないようにする（→ [cli](../control/cli.md#配布path)）。
- **`macos-option-as-alt = true`** … 物理 Option+<文字>を Alt（Meta）として符号化する。制御チャネルの `send_key` の alt は、この設定によらず Alt になる（→ [control/api](../control/api.md)）。未設定時の libghostty の自動判定は US / USInternational レイアウトだけ true で、ABC・JIS は false——Option+B が `∫` になる——ため既定で固定する。代償は、JIS 物理キーボードで `¥` キーを `\` に切り替えていない環境の `Option+¥`（`\`）と、ラテン系非 US 配列（German 等）で Option から打つ `{ } [ ] | \ @ ~` が Alt になること。`~/.config/ghostty` で `false` に戻せる。
- **`clipboard-read = deny`** … 端末アプリ発のクリップボード読み取り（OSC 52 / Kitty clipboard）を libghostty で断つ（→ [terminal/core](../terminal/core.md)）。OSC 52 の読み取り要求には応答しないので、応答を待つ端末アプリは待ち時間の後に空として扱う。`~/.config/ghostty` で `allow` に戻せる。`ask` にすると、確認が要る読み取りは Orbe の確認コールバックが拒否するので中身は渡らないが、応答は `deny` と異なり、クリップボードが空かどうかが端末アプリに分かる。
- **`copy-on-select = clipboard`・`middle-click-action = clipboard-paste`** … 選択するだけで NSPasteboard に入り、中クリックで NSPasteboard の文字列をペーストする（→ [terminal/core](../terminal/core.md)）。libghostty の macOS 既定では、選択しても自動コピーせず（`none`）、中クリックは selection クリップボードからのペースト（`primary-paste`）で selection クリップボードを持たない Orbe では無反応になるため、Orbe の既定として明示する。
- 絵文字の `font-codepoint-map` は層 1 に置かず、gui.conf（層 3）が**常時出力**する（単一出所・次節）。

## gui.conf（GUI 管理層）

設定パレット（[settings](../palette/settings.md)）が実効設定から再生成する層。実効設定の raw 値（明示されたキーだけ・既定へは解決しない）を sparse に書く。例外は 2 つの**常時行**。

- **`theme = light:OrbeLight,dark:OrbeDark` を設定値に関わらず常時書く**（全 nil でも空ファイルにはならない）——user の `~/.config/ghostty` の `theme =` を層 3 の後勝ちで恒久無効化し、ターミナル配色を Orbe の 2 枚に固定するため（`palette =` 等の個別色キー直書きは容認スコープ外）。ライト/ダークのどちらに見せるかはこの行でなくテーマ設定（外観スイッチ）が決める。
- **絵文字の `font-codepoint-map` は絵文字フォント設定から分岐する**: noto は emoji-presentation 全域（Unicode プロパティを実行時走査して範囲圧縮。chrome 側と同一の判定源＝端末とタブの対象集合が定義上一致）を同梱 Noto Color Emoji（sbix 変換版）へ map する行を常時書く。apple は行を出さない——libghostty が macOS で Apple Color Emoji を必ず fallback に挿すため放っておけば色付きで描け、奪う側の `font-family` を JetBrains 1 本に絞ってあるので横取りを打ち消す map は要らない。text-presentation の記号は map に含めず presentation で出し分ける。text 既定＋VS16 の文字（❤️ 等）は map 対象外＝端末セルでは Apple のまま（codepoint-map は VS 条件を表現できない）。map は font-family でないため後述の reset 非対象で、user 層の同名 map には後着の層 3 が勝つ。

`font-family` は gui.conf が解決順の最後で append されるため、既定チェーンへ単純追記すると選択が末尾に回って無視される——**空値でチェーンを reset → 選択をプライマリに据え直す**の 2 行を吐く（チェーンは層 1 と同じく 1 本に保つ）。絵文字の color 固定は上記の常時 codepoint-map が担い、reset の影響を受けない。背景不透明度は percent Int を整数演算で 2 桁固定の小数へ変換して書く（浮動小数の誤差を避ける）。ブラー・カーソル点滅は Bool をそのまま書き、nil なら行を出さず層 1 の既定に委ねる。カーソル色はテーマ側 `cursor-color`（accent トークン）固定で GUI から変更できない。出力行と順序は設定レジストリ（各項目の宣言を 1 箇所に集約）を走査して組む。

## 実効設定と反映

`regenerate` に渡すのは global 層にアクティブ workspace の上書き層を重ねた**実効設定**（[workspace](workspace.md)）。値の担体はスコープ非依存の均一レイヤで、**`harness-fallback-threshold`／`harness-fallback-overage` を除く全設定が workspace 上書き可**。この 2 つはアプリ全体専用で、workspace の上書き層にあっても実効設定へ重ねない。gui.conf に出るのはフォント/テーマ/背景/カーソル/絵文字系のみで、`default-agent`（起動するエージェントの既定を決めるときに対象 workspace の実効値を読む・[agent/launch](../agent/launch.md#検出と利用可能集合)）・`agent-command-claude`／`agent-command-codex`／`agent-command-agy`（対話タブの起動・再開時に対象 workspace の実効値を読む・[agent/launch](../agent/launch.md)）・`harness-fallback-threshold`／`harness-fallback-overage`（フォールバックの切替条件。親の初回送信・子の新規起動の判定と、使用量・優先順の表示で global 層の値を読み、変更は判定材料の変更として即時に伝わる・[agent/harness](../agent/harness.md#フォールバック優先順と温存)）・`harness-approval-policy`（新規ハーネス会話起動時の承認ポリシー初期値・対象 workspace の実効値を読む・[agent/harness](../agent/harness.md#委譲エージェントの所属層組問い合わせモデル切替)）・`harness-adapter-command-claude`／`harness-adapter-command-codex`／`harness-adapter-command-agy`（ハーネス ACP アダプタの起動・再接続時に対象 workspace の実効値を動的評価する・[agent/harness](../agent/harness.md#acp-アダプタの解決と公式-registry-管理)）・`agent-state-icons`／`tab-title-font-family`（chrome へ直配信・[chrome](../chrome/chrome.md)）・`menubar-notification-duration`（メニューバーのピルが立つ瞬間に発信元 workspace の実効値を読む・[menubar](../chrome/menubar.md)）・`job-default-*`（ジョブのステップが始まるときに読む・[ジョブの既定](#ジョブの既定)）・`scm-auto-fetch`（見えているエディター面が裏の fetch を欲しがるかを決めるときに自分の workspace の実効値を読み、設定が変われば決め直す・[editor/source-control](../editor/source-control.md)）は gui.conf を経由しない。

設定の値を書くのと、ハーネスの設定を会話へ反映するのは `SessionController`、画面と端末へ反映するのは `WindowController`。画面と端末への反映は集約点 `WindowController.applyActiveWorkspaceConfig()`（外観同期→gui.conf 再生成→config reload）に一本化し、**workspace 切替・起動復元・空 workspace アクティブ化の共有経路・初回起動・新規 workspace 作成（上書き無し＝global 実効へ切り替え、前 workspace の上書きを持ち越さない）・設定パレット適用**が呼ぶ。画面に載るのは常にアクティブ 1 workspace のみなので、全 surface へ一律伝播する reload で常に正しい。端末ホストには、libghostty が reload の後に知らせてくる設定（問い合わせに答える配色など）を、動いているすべての端末について渡す。シェルを起動するときの設定は、次に開く端末から効く。font-size のライブ反映は trailing デバウンスでキーリピートの連射を畳む。

## ジョブの既定

ジョブとステップのどちらにも指定が無いときに、[エージェントのステップ](jobs.md#確認待ち)に使う値。すべてのジョブに同じ指定を書かずに済ませるため。ステップが始まるときに、ジョブの workspace の実効値を読む。

| キー | 値 | 既定 |
|---|---|---|
| `job-default-approval-policy` | `ask`・`auto`・`never` | `auto` |
| `job-default-interaction-policy` | `wait`・`fail` | `wait` |
| `job-default-interaction-timeout` | 1〜31,536,000 秒 | 86,400（24 時間） |

設定パレットには行が無い。[`orb config`](../control/cli.md) と[制御 API](../control/api.md) で変える。

## 背景透過とブラー（host 側の配線）

背景不透明度は surface アルファ（libghostty）だけでは背景が合成されず透けないため、host NSWindow 側の透過を対で適用する（本家 ghostty 踏襲）: 透過かつ非フルスクリーンのとき窓を非不透明・ほぼ透明な背景色にし、それ以外は不透明へ戻す。適用は起動時・config reload 後（surface アルファ更新と同一 tick）・フルスクリーン遷移の 3 経路。判定に読む値はアクティブ workspace の実効設定（未構築の init 初回は global にフォールバック）。

同一 tick で chrome 各面へも透過を配る: 実効の不透明度/ブラーから `ChromeTranslucency`（実効 opacity・透過フラグ・ブラーフラグ）を更新し、Environment 注入された chrome 面（StatusRow・GlassPanel・端末上に浮く検索バー／補完 popup）が自分の地を薄めて端末面と veil 濃度を揃える。浮遊 popup は別ホストビューなので窓 delegate 経由でホルダーを解決し、hosting layer を非不透明にして素通し半透明を端末面まで通す。背景グローは透過時に不透明地を敷かない（二重 veil 回避）。GlassPanel はブラー ON で VisualEffectView を残し、OFF で外して素通し半透明にする（→ [layout](../chrome/layout.md)・[settings](../palette/settings.md)）。

`background-blur` は gui.conf 再生成＋reload だけでは効かない——macOS の背後ブラーは private CGS API 経由で、host が自分の NSWindow を渡して能動的に呼ぶ配線が必須。半径と「不透明なら適用しない」ゲートは libghostty(Zig) 側が config を読んで判定するため、Swift で再実装しない。フルスクリーンだけは Swift 側で除外する——フルスクリーン中は config の不透明度が据え置きで Zig 側は早期 return せず、opaque 窓の背後に blur を敷いても不可視で無駄なため。呼び出しは gui.conf 更新後の 3 経路: reload 後・**ウィンドウが key になった時**（起動時 init は窓が可視前で windowNumber 未確定＝CGS が効かないため、初回適用をここで担保する）・フルスクリーン遷移。

## テーマ（外観スイッチ）

テーマ設定は **Auto / Dark / Light**（[settings](../palette/settings.md)）で、実体は `NSApp.appearance`（auto=OS 追従）。chrome は動的トークンが、ターミナルは surface が effectiveAppearance を libghostty へ通知し、libghostty が返す soft の reload アクションを surface config の再適用へ回して、appearance 変化に**アプリ全体が揃って**追従する（非 soft＝キーバインドの reload_config はディスク再読込へ分岐）。アプリの外観が変わったときは、表示していない端末も含むすべての surface へ先に通知し、その後でアプリ全体へ通知する——アプリ全体の明暗が変わると、各 surface はそのときの自分の明暗を端末のプログラムへ知らせる（mode 2031）ので、逆の順では前の明暗を知らせるため。端末ホストが配色の問い合わせに答える値も、アプリの effectiveAppearance を libghostty へ通知し、知らせてくる設定から取って追従させる——読み込んだままの設定には、明暗のどちらの配色を使うかが入っていないため。ghostty のテーマ解決は finalize 時に最終値のみをファイルへ解決するため、user config の `theme = <stock名>` が中間層にあっても warning は出ない。バンドルには OrbeDark / OrbeLight の 2 枚のみ同梱する（`build-app.sh` が stock テーマを撤去する）。
