---
title: Orbe デザインシステム
description: 外観の思想・アクセシビリティ契約・状態言語。値の正は Sources/Orbe/DesignSystem/ の Swift コード
updated: 2027-01-01
---

# Orbe デザインシステム

Orbe は AI コーディングエージェントのためのネイティブ macOS ターミナル。外観は **dark = 温かい炭＋フロストガラス**（既定）、**light = 藤紙×電紫**（藤紙＋ガラス）で統一し、ターミナルと外側（chrome）を一体にする。

数値・色・書体・余白・モーションの正本（SSOT）は `Sources/Orbe/DesignSystem/` が持つ。本書は外観の思想と変えてはいけない契約だけを定める。

- semantic トークン: `DesignTokens.swift` および機能別 `DesignTokens+*.swift`（ガラス質感・elevation・glow は `DesignTokens+Glass.swift`）
- 端末 ANSI 16 色・chrome 共有アンカー: `OrbePalette.swift`（`app/themes/OrbeDark` / `OrbeLight` を生成）
- worktree 識別色 48 色: `WorktreePalette.swift`（`scripts/gen-worktree-palette.py` で生成、手編集しない）

## 1. 原則

1. **温かく、落ち着いて、密に。** 地は温かい炭／藤紙。装飾は最小、情報は密。
2. **色は状態と自分の出番に。** 無彩に近い土台の上で、色は **エージェントの状態（確定配色の温度分け）** と **自分の出番（電紫 accent＝選択・プロンプト）** にだけ使う。
3. **状態は 3 チャンネルで冗長に。** 動き＝working／吹き出し＝waiting／チェック＝done／zzz＝idle。色・形・動きのどれを失っても判別できる。
4. **選択は tint 塗り、タブだけ反転。** リスト行の選択は `selectionFill`（エディター面の一覧は `editor.listSelection`）の淡塗り。タブの選択のみ前景色を背景にした**反転表示**とし、背景を状態色で塗らない。左バー・下線・太字による選択弁別は使わない（タブ左端の 3px バーは worktree 識別色であり選択ではない。確認カードの複数問切替タブのみ例外）。
5. **ラベルはターミナル語。** 本文・プローズはシステムサンセリフ、ターミナル・ラベル・コード・ステータス語は monospace。
6. **トークンだけを参照する。** コンポーネントは `Theme.*` / `Color.theme.*` / `Font.theme.*` だけを使い、生 hex・`NSColor.systemXxx`・直書きフォントサイズを書かない。
7. **記号・マークは自前の図形で描く。** 成否・状態・注意・エラー・矢印などの印は `StatusGlyph.swift`・`MarkGlyph.swift` の `Path` で描き、フォント依存の Unicode 記号に頼らない。
8. **リズムと Reduce Motion。** 同種の遷移に別々の時間を使わない。`reduce motion` 環境では遷移を即時（`instant`）にし、ループアニメーションを止める（スピナーは静的な 3/4 円弧で working を判別可能に保つ）。

## 2. アクセシビリティ契約（最優先）

**色だけに意味を持たせない。** 意味は必ず形・記号・位置・文字のいずれかでも伝え、色は補強に回す。

- **成否は青／赤（赤と緑に頼らない）**: 成功＝青（`success`）＋レ点または札の語、エラー＝赤（`danger`）＋警告印。完了の緑（`state.done`）を成否に使わない。
- **git の色は青／黄／オレンジ（赤と緑に頼らない）**: 追加＝青（`diff.added`）、変更＝黄（`diff.modified`）、削除＝オレンジ（`diff.removed`）。diff の字は通常と同じ構文色で描き、増減は行の地と先頭記号（＋ / − / ±）・取り消し線・バッジ字で区別する。変わった字の地の上でコントラスト比 3:1 を下回る構文色だけを専用色（`editor.diffCharacter*`）に差し替える。
- **エージェント状態は形と動きが一次情報**: 4 状態すべてが固有の形を持ち、色なしで判別できる。件数表示は常に数字を併記する。
- **コントラスト**: テキスト階層は背景に対し WCAG AA（本文 4.5:1 / 大字 3:1）。`text.muted` は補助情報専用とし本文に使わない。エディター面の控えめな字・待ち色は light 側で 4.5:1 以上を確保する専用トークン（`editor.muted` / `editor.waiting`）を使う。
- **退いた姿の例外**: ウィンドウが main でない間、chrome だけが退く（端末・エディター本文の濃さは変えない）。非アクティブ時の chrome 文字は AA を下回ってよい（前面復帰で即座に戻る）。

## 3. エージェント状態の言語

形状の正本は `Sources/Orbe/DesignSystem/StatusGlyph.swift`。

| 状態 | 色 | 形・動き | 意味 |
|---|---|---|---|
| working | `state.working`（青） | 3/4 円弧・`spin` | 実行中（accent とは別色相に分離） |
| waiting | `state.waiting`（黄） | 吹き出し・`float` | 入力待ち（最優先で気づかせる） |
| done | `state.done`（緑） | チェック入り角丸四角・静止 | 完了（表示中のタブでは完了後の操作で既読。通常は idle、ハーネスの初回送信時の接続失敗は状態なしに変わる） |
| idle | `state.idle`（グレー） | zzz・静止 | 休止（タブでは非表示、ストリップと一覧に計上） |
| dormant | `state.dormant`（muted） | zzz・減光 | 休眠エージェント |

反転面（選択タブ）の上では対テーマ色（`state.*Inverse`）を使う。

## 4. ターミナル本体（Ghostty）

- **配色**: ANSI 16 色と端末 bg/fg/cursor/selection は `OrbePalette.swift` が正本で、`app/themes/OrbeDark` / `OrbeLight` を生成する（`OrbePaletteTests` が WCAG AA コントラストと生成物の一致を検証）。
- **テーマ選択**: ユーザーが選べるのは **Auto / Dark / Light** の外観スイッチのみ。ターミナル配色自体は選べず、`gui.conf` が Orbe のテーマ 2 枚へ固定する。
- **背景透過**: 既定の半透明端末越しに最背面の背景グローが滲む。不透明度とブラーは設定パレットから変更できる。

## 5. 設計判断（機能維持のための上乗せ）

「装飾は最小」を貫くと落ちるが、実運用に要る要素を Orbe の様式で吸収している。

- **TopBar の cwd / build-id**: workspace 名の後ろに `muted` で後置する。
- **連内「＋」と `worktree` ボタン**: 今の連にタブを足す入口（選択セグメント内）と、別 worktree で開く入口（破線枠）を分離して置く。
- **タブの横スクロール**: 最小幅を下回って文字が読めなくなるまで潰さず、溢れは横スクロールに回す。
- **設定パレット**: 独立ウィンドウを持たず、他パレットと同じカード様式とドリルイン構造に揃える。
- **確認カードの複数問タブ**: 直下の選択肢リストが `selectionFill` 塗りを使うため、視覚階層を分ける唯一の例外として下線タブ＋太字を用いる。
