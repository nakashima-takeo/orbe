---
title: Orbe デザインシステム
description: 外観の思想・契約を記す自由記述ドキュメント。値の正は DesignSystem/ の Swift、思想・契約の正は本書
updated: 2026-12-18
---

# Orbe デザインシステム

> ステータス: v0.30.0 · 2026-12-18
> 値の正（SSOT）: chrome/semantic は `Sources/Orbe/DesignSystem/DesignTokens.swift`（機械可読ミラー `docs/design/tokens.json`）／ 識別色（端末 ANSI 16 色・chrome 共有アンカー）は `Sources/Orbe/DesignSystem/OrbePalette.swift`（端末 conf を生成し、chrome アンカーへ定数を供給）／ worktree 識別色 48 色（24 色相 × 2 トーン）を dark / light 別に持つ表は `Sources/Orbe/DesignSystem/WorktreePalette.swift`（`scripts/gen-worktree-palette.py` が oklch から生成・手で編集しない）。
> ガラス質感・elevation・glow は `Sources/Orbe/DesignSystem/DesignTokens+Glass.swift` が所有（本書は再定義しない）。
> エディター面のトークン（`editor.*` / `diff.*` / `syntax.*` / `type.editor*` / `layout.editor*` / `opacity.editor*` / `stroke.editor*` / `editorSlider*` `editorScrollbar*`）は `Sources/Orbe/DesignSystem/DesignTokens+Editor.swift` が所有。ただし PR のパネル・PR の概要・PR のコメントの色・字・寸法・モーション（§5 の PR panel・PR overview・PR comments・PR bar parts・PR review popup が使うものと、§2.3 の type の `editorPr…` の行・`motion.editorPrThreadHighlight`）は `Sources/Orbe/DesignSystem/DesignTokens+PullRequest.swift` が所有。上のバーの共通の部品（§5 の Editor bar の札・アイコンのボタン・右端の主な操作のボタン）のトークンは `Sources/Orbe/DesignSystem/DesignTokens+EditorBar.swift`、上のバーの右下の置き場（§5 の Editor dock）のトークンは `Sources/Orbe/DesignSystem/DesignTokens+EditorDock.swift`、1 行の入力欄の枠（§5 の Field frame）のトークンは `Sources/Orbe/DesignSystem/DesignTokens+EditorField.swift`、面の中の確認（§5 の Editor confirm）の字と寸法は `Sources/Orbe/DesignSystem/DesignTokens+EditorConfirm.swift`（幕の色 `editor.confirmVeil` は `DesignTokens+Editor.swift`）、Changes の上のバーの部品とコミットのポップアップ（§5 の Changes bar parts・Commit popup）のトークンは `Sources/Orbe/DesignSystem/DesignTokens+EditorCommit.swift`、ソース管理パネルと区分の一覧の先頭の帯（§5 の Source control panel。§2.3 の type の `editorScm…` の行）の字と寸法は `Sources/Orbe/DesignSystem/DesignTokens+SourceControl.swift`、差分のファイルの見出し（§5 の Diff file header）の字・寸法・不透明度・見出し状態色は `Sources/Orbe/DesignSystem/DesignTokens+EditorDiffHeader.swift`、diff の本体・畳んだ未変更行の帯・3 層差分の重なりステップ見出し・操作ガター・変更行選択と選択バナー（§5 の Diff body・Diff fold band・Diff selection banner）の字・寸法・不透明度・各状態色は `Sources/Orbe/DesignSystem/DesignTokens+EditorDiff.swift` が所有（基本の diff 色は `DesignTokens+Editor.swift`）。
> 内蔵ブラウザ層（Z=2）のトークン（`browser.*` / `type.browser*` / `layout.browser*` / `opacity.browser*`）は `Sources/Orbe/DesignSystem/DesignTokens+Browser.swift` が所有。
> ハーネスストリーム UI（Z=0）のトークン（`harness.*` / `type.harness*` / `layout.harness*` / `opacity.harness*` / `motion.harness*`）は `Sources/Orbe/DesignSystem/DesignTokens+Harness.swift` が所有。ただしカード直結ポップオーバー・Usage フッター帯・親 CLI 切替の境界線（`harness.usageBar…` / `type.harnessPopover…` `harnessUsage…` `harnessHandoff…` / `layout.harnessPopover…` `harnessUsage…` `harnessComposerOuterPadBottomWithFooter` `harnessHandoff…` / `opacity.harnessUsageFooter…` `harnessPopoverRowDisabled`）は `Sources/Orbe/DesignSystem/DesignTokens+HarnessPopover.swift` が所有。
> 本書は思想・契約を記す自由記述ドキュメントで、**思想・契約の正は本書、値の正は上記 Swift**。Orbe の外観の**正**はこのリポジトリの中で閉じている。ただしコード中の一部コメントは、値が決まった経緯の記録として設計見本（リポジトリ外）を引用する——それは出所の記録であって、正ではない。

Orbe は AI コーディングエージェントのためのネイティブ macOS ターミナル。外観は
**dark = 温かい炭＋フロストガラス**（既定）、**light = 藤紙×電紫**（藤紙＋ガラス）。chrome（StatusRow・タブ・パレット・検索・オンボーディング）をこの semantic トークンで統一し、ターミナルと外側を一体にする。

---

## 1. 原則

1. **温かく、落ち着いて、密に。** 地は温かい炭／藤紙。装飾は最小、情報は密。
2. **色は状態と自分の出番に。** 無彩に近い土台の上で、色は **エージェントの状態（確定配色の温度分け）** と **自分の出番（電紫 accent＝選択・プロンプト）** にだけ使う。
3. **状態は3チャンネルで冗長に。** 動き=working／吹き出し=waiting／チェック=done／zzz=idle。色・形・動きのどれを失っても判別できる（→ §3・§4）。
4. **選択は tint 塗り、タブだけ反転。** リスト行の選択は `selectionFill` の淡塗り（エディター面の一覧は `editor.listSelection`）。タブの選択のみ前景色を背景にした**反転表示**（背景を状態色で塗らない）。左 3px バー・下線・太字による選択弁別は使わない。
5. **ラベルはターミナル語。** UI 本文・プローズはシステムサンセリフ、ターミナル・ラベル・コード・ステータス語は monospace。
6. **ガラスは Glass に委任。** フロストガラスの面・ぼかし・影・温度 glow は `DesignTokens+Glass.swift`（別ファイル）が持つ。本書のトークンは非ガラスの色・字・余白・角丸・モーション。
7. **トークンだけを参照する。** コンポーネントは semantic 名（`Theme.Color.textSecondary` 等）だけを使い、生 hex・`NSColor.systemXxx`・直書き `ofSize:` を書かない。
8. **記号・マークは基本的にすべて手作りする。** 成否・状態・注意・エラー・受け皿・外へ開く矢印などの印は、自前の図形（SwiftUI の `Path`。`StatusGlyph.swift`・`MarkGlyph.swift`）で描く。文字コードの記号（✓・×・↗・⚠ など）やシステムのアイコンを印に使わない——字形がフォントで変わり、無いこともあるため。品質の高い印のセットを使うことは否定しない。

---

## 2. トークン

### 2.1 色 — semantic 役割名で
各色は dark / light の2値を持ち、`NSAppearance` で自動的に出し分ける。alpha 付きは重ねる面（tint）。

| token | 役割 | dark | light |
|---|---|---|---|
| `bg.base` | 不透明ベース | `#171420` | `#fcfbfe` |
| `bg.sunken` | 行地・gutter・淡い面 | `rgba(255,255,255,.03)` | `rgba(58,49,81,.05)` |
| `bg.deepest` | 最深・トグル溝 | `rgba(255,255,255,.04)` | `rgba(58,49,81,.04)` |
| `surface.0` | 面 | `rgba(255,255,255,.03)` | `rgba(58,49,81,.05)` |
| `surface.1` | 罫線・secondary 枠 | `rgba(199,185,235,.08)` | `rgba(110,90,170,.12)` |
| `surface.2` | 面（強）・強枠 | `rgba(199,185,235,.10)` | `rgba(110,90,170,.15)` |
| `text.primary` | 本文・選択ラベル・タブ反転面の地 | `#e6e1f0` | `#3a3151` |
| `text.secondary` | 通常ラベル・非選択タブ文字 | `#b8afc4` | `#5f5678` |
| `text.tertiary` | 三次 | `#8b8397` | `#8d85a3` |
| `text.muted` | 非アクティブ・補助・ヒント | `#8b8397` | `#8d85a3` |
| `text.mutedInactive` | 窓が main でない間、`text.muted` だった chrome の文字をさらに一段沈める色（§5.1） | `#6f6880` | `#a49cb5` |
| `accent.primary` | 選択・自分の出番・プロンプト | `#9068f0` | `#6d43d8` |
| `accent.focus` | フォーカス | `#9068f0` | `#6d43d8` |
| `accent.bright` | accent の明色変種（tint(accent) 面上の強調文字・タブ行の挿入キャレット） | `#b18aff` | `#6d43d8` |
| `on.accent` | accent 塗り上のインク＝地色 | `#171420` | `#fcfbfe` |
| `success` | 成功（青） | `#85adff` | `#1f66c9` |
| `danger` | エラー（赤） | `#d16969` | `#b4144a` |
| `conflict` | 競合＝注意色（黄・ANSI黄） | `#e2cd6d` | `#b17b00` |
| `state.working` | エージェント実行中 | `#85adff` | `#1f66c9` |
| `state.waiting` | 要応答 | `#eec25a` | `#b17b00` |
| `state.done` | 完了 | `#82d894` | `#279a4d` |
| `state.idle` | 休止 | `#8a82b8` | `#8b82a8` |
| `state.dormant` | 休眠 | `#8b8397` | `#8d85a3` |
| `state.workingInverse` | 反転面上の working | `#1f66c9` | `#85adff` |
| `state.waitingInverse` | 反転面上の waiting | `#b17b00` | `#eec25a` |
| `state.doneInverse` | 反転面上の done | `#279a4d` | `#82d894` |
| `statusText` | ステータスストリップの件数 | `#cad3f5` | `#4d4368` |
| `stripDivider` | ストリップの区切り線 | `rgba(255,255,255,.12)` | `rgba(58,49,81,.16)` |
| `checkStroke` | done グリフの check 線 | `#0a0a0a` | `#f3f0fa` |
| `accentCheckStroke` | accent 塗り面上の ✓（clean のチェックボックス） | `#ffffff` | `#f3f0fa` |
| `tab.rowBg` | タブ行全幅の地 | `rgba(0,0,0,.28)` | `rgba(58,49,81,.08)` |
| `tab.segBg` | 単独タブ（1 枚の連）の地 | `rgba(255,255,255,.10)` | `rgba(58,49,81,.06)` |
| `tab.groupBg` | グループ（2 枚以上の連）の地の下敷き（上に `worktree.tint` を重ねる） | `rgba(255,255,255,.04)` | `rgba(58,49,81,.02)` |
| `worktree.bar[0…47]` | 連の左端の worktree 識別色（番号は basename のハッシュでテーマ共通・色はテーマごと。dark は暗い chrome の上で光るトーン、light は白い紙面の上で沈むトーン） | `WorktreePalette.dark` | `WorktreePalette.light` |
| `worktree.tint[0…47]` | グループの地に重ねる識別色の淡塗り | `WorktreePalette.dark` の各色 .12 | `WorktreePalette.light` の各色 .14 |
| `worktree.frame[0…47]` | グループの器の外側 1px 枠 | `WorktreePalette.dark` の各色 .38 | `WorktreePalette.light` の各色 .45 |
| `tab.divider` | グループ内セルの区切り線（識別色を敷いた地の上でも読める濃さ） | `rgba(255,255,255,.14)` | `rgba(58,49,81,.16)` |
| `tab.activeText` | 選択セグメント（反転面）の文字 | `#171420` | `#f3f0fa` |
| `tab.activeBgInactive` | 窓が main でない間の選択セルの地（反転をやめた控えめな地。§5.1） | `rgba(255,255,255,.16)` | `rgba(58,49,81,.12)` |
| `editor.ghost` | 沈んだ塗り（アバターの地など） | `#3d3752` | `#d9d3e6` |
| `editor.sidebarGround` | 左の列のパネルの地（沈み面。エクスプローラー・検索・ソース管理・PR のパネルで共通） | `rgba(8,6,12,.32)` | `rgba(58,49,81,.05)` |
| `editor.listSelection` | エディターの一覧の選択の地（左の列の行・PR のパネルの切り替え・一覧の器。焦点の有無で変えない） | `rgba(144,104,240,.17)` | `rgba(109,67,216,.13)` |
| `editor.text` | エディター面の 2 段目の文字——コードの素文字・ファイル名（dark / light とも `statusText` と偶然同値だが別トークン） | `#cdc7e2` | `#4d4368` |
| `editor.tertiary` | エディター面の三次の文字（`text.tertiary` は `text.muted` の別名なので別値） | `#6d667a` | `#aca4bd` |
| `editor.muted` | エディター面の控えめな字と印（dark は `text.muted` を返す） | `#8b8397` | `#736b89` |
| `editor.waiting` | エディター面の待ちの字と印——修正依頼・実行中・コメントの数・未送信の数（dark は `state.waiting` を返す） | `#eec25a` | `#8f6400` |
| `editor.waitingInk` | エディター面の待ちの色の地と枠の基色（そのまま塗るか、view 側で α を掛ける。`state.waiting` の別名） | `#eec25a` | `#b17b00` |
| `editor.caution` | 注意の黄——検索の一致の地・PR の概要の手元とのずれなど（dark は `conflict` と偶然同値だが light が違い、git 競合でもない） | `#e2cd6d` | `#a07f0c` |
| `diff.added` | git の追加（青）——ガター・A / U のバッジと名前・印・diff の記号と行の地の基 | `#5ea8ff` | `#0969da` |
| `diff.removed` | git の削除（オレンジ）——ガターの三角・印・diff の記号と行の地の基 | `#f0883e` | `#bc4c00` |
| `diff.modified` | git の変更（黄）——ガター・M のバッジと名前・印 | `#e2cd6d` | `#8a6d00` |
| `editor.onDanger` | danger の地の上の字（§5 Large button の「破棄」） | `#ffffff` | `#ffffff` |
| `editor.barGroove` | 上のバーの画面の切り替えの溝の地（§5 Editor bar） | `rgba(8,6,12,.32)` | `rgba(58,49,81,.05)` |
| `editor.barInset` | 上のバーの溝の内側の影と、選んだ項目の下に落とす影の色（§5 Editor bar） | `rgba(0,0,0,.40)` | `rgba(58,49,81,.14)` |
| `editor.confirmVeil` | 面の中の確認の幕（§5 Editor confirm） | `rgba(0,0,0,.42)` | `rgba(58,49,81,.20)` |
| `surfaceInk` | カード・面の基色（view 側で α を掛ける。HelpCard・MenuBar、エディター面の hover 地 .045 / 上のバーの押された姿 .08・選んだ項目 .11 / キーの札 .07） | `#ffffff` | `#3a3151` |
| `sunkInk` | 沈み面の基色（dark は scrim と同じ暗幕の基色）。view 側で α を掛ける（light は ×0.3） | `#0a080e` | `#3a3151` |
| `editor.lineNumber` | 行番号（`editor.muted` の α。dark .55・light .8） | `rgba(139,131,151,.55)` | `rgba(115,107,137,.80)` |
| `editor.whitespace` | 見せる空白の丸点（`text.muted` の α .55） | `rgba(139,131,151,.55)` | `rgba(141,133,163,.55)` |
| `editor.diffHatch` | 並列の diff の、左右を揃えるための空き（詰め物）の斜線（`text.muted` の α `opacity.editorDiffHatch`） | `rgba(139,131,151,.30)` | `rgba(141,133,163,.30)` |
| `editor.diffStepStagedGround` | 3 層差分の重なり上段（ステージ済み）のコード行の下地（`accent.primary` の α `opacity.editorDiffStepStagedGroundDark` / `Light`） | `rgba(144,104,240,.075)` | `rgba(109,67,216,.065)` |
| `editor.diffStepStagedCapGround` | 3 層差分の重なり上段見出しの地（`accent.primary` の α `opacity.editorDiffStepStagedCapDark` / `Light`） | `rgba(144,104,240,.13)` | `rgba(109,67,216,.12)` |
| `editor.diffStepStagedLine` | 3 層差分の重なり上段上線（実線）と下段上線（破線）の色（`accent.primary` の α `opacity.editorDiffStepStagedLine`） | `rgba(144,104,240,.26)` | `rgba(109,67,216,.26)` |
| `editor.diffStepStagedAddedRow` / `RemovedRow` | 3 層差分の重なり上段の追加・削除行の地（`diff.added` / `diff.removed` の α `opacity.editorDiffStepStagedRow`） | `rgba(94,168,255,.10)` / `rgba(240,136,62,.10)` | `rgba(9,105,218,.10)` / `rgba(188,76,0,.10)` |
| `editor.diffStepUnstagedCapGround` / `Bar` | 3 層差分の重なり下段（未ステージ）の見出し地と左端バー（`surfaceInk` の α `opacity.editorDiffStepUnstagedCap` / `Bar`） | `rgba(255,255,255,.035)` / `rgba(255,255,255,.22)` | `rgba(58,49,81,.035)` / `rgba(58,49,81,.22)` |
| `editor.diffStepBlockBottomLine` | 3 層差分の重なりブロック下端線（`borderInk` の `opacity.editorDiffHeaderLine`、light ×`editorHairlineLight`） | `rgba(199,185,235,.14)` | `rgba(110,90,170,.196)` |
| `editor.diffStagedHunkGround` | ステージ済みハンクの微かな面下地（`accent.primary` の α `opacity.editorDiffStagedHunk`） | `rgba(144,104,240,.024)` | `rgba(109,67,216,.024)` |
| `editor.diffGutterLine` | 操作ガターの 1px 罫線（`surface.1` の別名） | `rgba(199,185,235,.08)` | `rgba(110,90,170,.12)` |
| `editor.diffGutterResizeHighlight` | 並列操作ガター余白ホバー・ドラッグ時の左右 1px リサイズ強調線（`accent.primary` の α `opacity.editorDiffGutterResizeHighlight`） | `rgba(144,104,240,.55)` | `rgba(109,67,216,.55)` |
| `editor.diffGutterStagedFill` / `SelectedFill` / `AccentLine` | 操作ガターのステージ済み帯・選択帯の塗りと左右 1px 罫線（`accent.primary` の α `.14` / `.22` / `.28`） | `rgba(144,104,240,.14)` / `.22` / `.28` | `rgba(109,67,216,.14)` / `.22` / `.28` |
| `editor.diffGutterStageFill` / `StageBorder` | 操作ガターの未ステージ ＋ ボタンの通常塗り・枠（`surfaceInk` の α `.09` / `.08`） | `rgba(255,255,255,.09)` / `.08` | `rgba(58,49,81,.09)` / `.08` |
| `editor.diffGutterDiscardIcon` / `DiscardHover` | 操作ガターの破棄ボタンの通常アイコン色（`editor.muted` `.72`）・ホバー塗り（`danger` `.16`） | `rgba(139,131,151,.72)` / `rgba(209,105,105,.16)` | `rgba(115,107,137,.72)` / `rgba(180,20,74,.16)` |
| `editor.diffGutterUnstageHover` / `Border` | 操作ガターのステージ解除ボタンのホバー塗り（`bg.base` と `accent.primary` の `.28` 混色）・枠（`accent.primary` `.55`） | `#392c5a` / `rgba(144,104,240,.55)` | `#d4c7f3` / `rgba(109,67,216,.55)` |
| `editor.diffNumberSelectHover` / `SelectedRowOverlay` | 変更行の番号ホバー地（`accent.primary` `.14`）・選択中行全体の重ね塗り（`.16`） | `rgba(144,104,240,.14)` / `.16` | `rgba(109,67,216,.14)` / `.16` |
| `editor.diffSelectedNumberBackground` / `Text` | 変更行選択中の行番号背景（`accent.primary` の別名）・文字色（`on.accent` の別名） | `#9068f0` / `#171420` | `#6d43d8` / `#fcfbfe` |
| `editor.diffSelectionBannerGround` / `Line` | 行選択バナーの背景（`bg.base` と `accent.primary` の `.18` 混色）・下端 1px 罫線（`accent.primary` `.45`） | `#2d2345` / `rgba(144,104,240,.45)` | `#e2daf7` / `rgba(109,67,216,.45)` |
| `editor.diffHeaderStagedGround` / `Line` | 全ステージ済みファイル見出しの背景（`bg.base` と `accent.primary` の `.14` 混色）・上下罫線（`accent.primary` `.34`） | `#28203d` / `rgba(144,104,240,.34)` | `#e8e1f9` / `rgba(109,67,216,.34)` |
| `editor.diffHeaderButtonHover` / `StageFill` / `StageHover` / `StagedHoverBorder` | Changes 見出しアイコンボタンのホバー・＋ 塗り・ステージホバー・✓ 解除ホバー枠 | `rgba(255,255,255,.10)` / `.08` / `rgba(144,104,240,.26)` / `.45` | `rgba(58,49,81,.10)` / `.08` / `rgba(109,67,216,.26)` / `.45` |
| `editor.diffHeaderDiscardIcon` / `DiscardHover` / `ProgressTrack` | Changes 見出しの破棄アイコン・ホバー塗り・一部ステージ進捗リングの未完了トラック | `rgba(139,131,151,.72)` / `rgba(209,105,105,.16)` / `rgba(255,255,255,.18)` | `rgba(115,107,137,.72)` / `rgba(180,20,74,.16)` / `rgba(58,49,81,.18)` |
| `editor.selection` | 本文の選択の地・ミニマップの選択 | `#264f78` | `#add6ff` |
| `editor.selectionInactive` | 焦点の無い面の選択の地 | `#3a3d41` | `#e5ebf1` |
| `editor.findMatch` | 検索の一致の地・ミニマップの一致 | `rgba(234,92,0,.33)` | `rgba(234,92,0,.33)` |
| `editor.findMatchCurrent` | 現在の一致の地（不透明・選択の地の上） | `#9e6a03` | `#a8ac94` |
| `editor.findLine` | 現在の一致の行全体の地 | `rgba(255,255,255,.043)` | `rgba(253,255,0,.2)` |
| `editor.selectionOccurrence` | 選択文字列の他の出現の地（面に焦点が無いとき α 半分）・ミニマップの語の出現 | `rgba(173,214,255,.15)` | `rgba(173,214,255,.5)` |
| `editor.wordOccurrence` | キャレットの語の出現の地 | `rgba(87,87,87,.72)` | `rgba(87,87,87,.25)` |
| `editor.minimapSlider` / `Hover` / `Active` | ミニマップの帯（普段・帯の上・ドラッグ中） | `rgba(121,121,121,.2)` / `rgba(100,100,100,.35)` / `rgba(191,191,191,.2)` | `rgba(100,100,100,.2)` / `rgba(100,100,100,.35)` / `rgba(0,0,0,.3)` |
| `editor.scrollbarSlider` / `Hover` / `Active` | スクロールバーのつまみ（普段・つまみの上・ドラッグ中） | `rgba(121,121,121,.4)` / `rgba(100,100,100,.7)` / `rgba(191,191,191,.4)` | `rgba(100,100,100,.4)` / `rgba(100,100,100,.7)` / `rgba(0,0,0,.6)` |
| `editor.rulerFind` | スクロールバーの印——検索の一致 | `rgba(209,134,22,.49)` | 同 |
| `editor.rulerOccurrence` | スクロールバーの印——語の出現 | `rgba(160,160,160,.8)` | 同 |
| `editor.scrollShadow` | 先頭の行が上へ隠れている間の本文の上端の影 | `#000000` | `#dddddd` |
| `editor.minimapShadow` | 本文が右に続くときのミニマップ左端の影 | `rgba(0,0,0,.08)` | 同 |
| `syntax.keyword` | 構文: キーワード | `#569cd6` | `#2f63c9` |
| `syntax.keywordControl` | 構文: 制御の流れ（return / if / for / import …） | `#c586c0` | `#a03a98` |
| `syntax.type` | 構文: 型 | `#4ec9b0` | `#178a72` |
| `syntax.function` | 構文: 関数 | `#dcdcaa` | `#7a6c10` |
| `syntax.string` | 構文: 文字列 | `#ce9178` | `#b0562a` |
| `syntax.comment` | 構文: コメント | `#7a7387` | `#8d87a0` |
| `syntax.variable` | 構文: 変数・引数・プロパティ | `#9cdcfe` | `#2a7bbd` |
| `syntax.punctuation` | 構文: 記号・演算子・区切り | `#d4d4d4` | `#4a4658` |
| `browser.barBorder` | ブラウザツールバー下端・サイドバー右端・区切り線の 1px 線（`borderInk`） | `rgba(199,185,235,.08)` | `rgba(110,90,170,.12)` |
| `browser.sheetBorderFocus` | 右シート左端の 1px 境界線（フォーカス / ホバー時） | `rgba(199,185,235,.18)` | `rgba(110,90,170,.22)` |
| `browser.sheetBorderSoft` | 右シート左端の 1px 境界線（非フォーカス時） | `rgba(199,185,235,.12)` | `rgba(110,90,170,.14)` |
| `browser.leftVeil` | 右シート＋ブラウザ焦点＋非 Peek 時の左層ベール（`sunkInk`） | `rgba(10,8,14,.22)` | `rgba(58,49,81,.06)` |
| `browser.shadowTint` | 右シート左落ち影（フォーカス dark .62 offset `-28,0` r32 / light .22 offset `-22,0` r27、非フォーカス dark .34 offset `-14,0` r18 / light .12 offset `-10,0` r14）および狭幅オーバーレイサイドバー右落ち影（dark .45 offset `14,0` r20 / light .18 offset `10,0` r16）の基色 | `#000000` | `#463278` |
| `browser.peekRail` | 右シート Peek 時の右端 2pt ライン（`accent.primary` .65） | `rgba(144,104,240,.65)` | `rgba(109,67,216,.65)` |
| `browser.resizeLine` | 左端ドラッグハンドルの 2pt 強調線（`accent.primary` .85） | `rgba(144,104,240,.85)` | `rgba(109,67,216,.85)` |
| `browser.sidebarBg` | ブラウザサイドバーの不透明地（100% 不透明、`ChromeTranslucency` 非適用） | `#14111b` | `#f3effa` |
| `browser.sidebarScrim` | 狭幅オーバーレイサイドバー背面の暗幕 | `rgba(10,8,14,.36)` | `rgba(58,49,81,.14)` |
| `browser.localBadge` / `browser.localBadgeInk` | ローカルスペースのティール角丸バッジ地と文字色 | `#7fd0c3` / `#14111b` | `#178a76` / `#fcfbfe` |
| `browser.liveDot` | LIVE 自動検知の稼働中ドット（塗り円＋穏やかな発光影） | `#82d894` | `#279a4d` |
| `browser.liveBadgeText` | LIVE セクション見出し（稼働あり時）・下端ピル件数文字 | `#7fd0c3` | `#178a76` |
| `browser.livePillBg` | 下端ローカルスペースボタンの稼働件数ピル地 | `rgba(127,208,195,.14)` | `rgba(23,138,118,.14)` |
| `browser.profile.{green,blue,amber,purple,pink,teal}` | ブラウザプロファイル識別色 6 色 | `#82d894` / `#85adff` / `#e0a97c` / `#b18aff` / `#e06c75` / `#7fd0c3` | `#279a4d` / `#2563c9` / `#bf6a2e` / `#6d43d8` / `#c8323e` / `#178a76` |
| `browser.sunken` | Find バー・Console フッタ・倍率セグメント溝の沈み地 | `rgba(8,6,12,.36)` | `rgba(58,49,81,.05)` |
| `browser.consoleBadgeBg` | ツールバー Console エラー件数バッジ地 | `rgba(209,105,105,.20)` | `rgba(224,45,51,.16)` |
| `browser.consoleRowErrorBg` | Console / Network エラー行の淡塗り | `rgba(209,105,105,.11)` | `rgba(224,45,51,.10)` |
| `browser.consoleRowWarnBg` | Console / Network 警告行の淡塗り | `rgba(226,205,109,.10)` | `rgba(160,127,12,.10)` |
| `browser.consoleWarn` | Console / Network 警告の印と文字 | `#e2cd6d` | `#a07f0c` |
| `browser.dialogScrim` | ビュー内 JS ダイアログ背面の暗幕 | `rgba(10,8,14,.48)` | `rgba(58,49,81,.22)` |
| `browser.handoffCardBg` | 外部転送案内カードの地 | `#1e1a26` | `#ffffff` |
| `browser.handoffCardBorder` | 外部転送案内カードの 1px 枠 | `rgba(199,185,235,.15)` | `rgba(110,90,170,.22)` |
| `browser.handoffBadgeBg` | 外部転送案内カードバッジの地 | `rgba(226,205,109,.15)` | `rgba(160,127,12,.14)` |
| `browser.handoffRuleFill` | 外部転送案内カード内ルール切替行の淡塗り | `rgba(255,255,255,.045)` | `rgba(58,49,81,.045)` |
| `harness.codeBg` | ハーネスストリーム内のインラインコード・コードブロック・待機プレビューの淡地 | `rgba(255,255,255,.048)` | `rgba(58,49,81,.055)` |
| `harness.diffAddedBg` | ハーネスログ展開 diff 追加行の淡地（diff.added 基調） | `rgba(94,168,255,.10)` | `rgba(9,105,218,.09)` |
| `harness.diffRemovedBg` | ハーネスログ展開 diff 削除行の淡地（diff.removed 基調） | `rgba(240,136,62,.10)` | `rgba(188,76,0,.09)` |
| `harness.logGuide` | 展開ログ左端の縦ガイド線・強めの区切り線 | `rgba(199,185,235,.15)` | `rgba(110,90,170,.22)` |
| `harness.bannerBorder` | 上部接続バナー下端の 1px 線 | `rgba(199,185,235,.12)` | `rgba(110,90,170,.16)` |
| `harness.bannerNeutralBg` | 上部接続バナーの通常淡地（再開中・未接続過去ログ） | `rgba(255,255,255,.035)` | `rgba(58,49,81,.04)` |
| `harness.bannerWarningBg` | 上部接続バナーの注意淡地（アダプタ未導入・膠着強調） | `rgba(238,194,90,.08)` | `rgba(177,123,0,.08)` |
| `harness.bannerDangerBg` | 上部接続バナーの失敗淡地（再開失敗・致命終了） | `rgba(209,105,105,.11)` | `rgba(180,20,74,.09)` |
| `harness.textSubtle` | メタ行・完了メタ行・思考行・ログ補足・diff 行番号・パンくず右端ヒントの静かな文字色 | `#7d758c` | `#827a98` |
| `harness.userSurface` | ユーザー発話カードの電紫の淡地 | `rgba(144,104,240,.09)` | `rgba(109,67,216,.07)` |
| `harness.userSurfaceBorder` | ユーザー発話カードの 1px 枠 | `rgba(177,138,255,.18)` | `rgba(109,67,216,.17)` |
| `harness.userSurfaceHighlight` | ユーザー発話カード上端の内側ハイライト | `rgba(255,255,255,.05)` | `rgba(255,255,255,.75)` |
| `harness.userTextStrong` | ユーザー発話カードの本文色 | `#f2eefc` | `#271e3f` |
| `harness.composerBg` | 浮遊コンポーザーカードの面 | `rgba(31,27,44,.86)` | `rgba(255,255,255,.94)` |
| `harness.composerBorder` | 浮遊コンポーザーカードの通常枠 | `rgba(199,185,235,.18)` | `rgba(110,90,170,.22)` |
| `harness.composerBorderFocus` | 入力欄フォーカス時のカード枠 | `rgba(154,118,245,.62)` | `rgba(109,67,216,.58)` |
| `harness.composerInnerShimmer` | カード上端の内側ハイライト | `rgba(255,255,255,.07)` | `rgba(255,255,255,.96)` |
| `harness.composerFocusHalo` | 入力欄フォーカス時のカード外輪 | `rgba(144,104,240,.14)` | `rgba(109,67,216,.12)` |
| `harness.composerShadow` | 浮遊コンポーザーカードの影 | `rgba(0,0,0,.42)` | `rgba(70,50,120,.11)` |
| `harness.composerLiveBorder` | 稼働中のカード枠 | `rgba(133,173,255,.56)` | `rgba(31,102,201,.54)` |
| `harness.composerLiveHalo` | 稼働中のカード外周の発光 | `rgba(133,173,255,.16)` | `rgba(31,102,201,.14)` |
| `harness.composerWaitingBorder` | 確認待ち中のカード枠 | `rgba(238,194,90,.44)` | `rgba(177,123,0,.48)` |
| `harness.composerWaitingHalo` | 確認待ち中のカード外周の控えめな発光 | `rgba(238,194,90,.10)` | `rgba(177,123,0,.10)` |
| `harness.liveCapBg` | ライブキャップの淡い稼働色地 | `rgba(133,173,255,.095)` | `rgba(31,102,201,.085)` |
| `harness.liveCapSheen` | ライブキャップ上端 2px ラインを流れる光流 | `rgba(255,255,255,.70)` | `rgba(255,255,255,.85)` |
| `harness.sendIdleBg` | 空入力・待機時の送信ボタンの地 | `rgba(144,104,240,.20)` | `rgba(109,67,216,.14)` |
| `harness.sendIdleFg` | 空入力・待機時の送信ボタンの前景色 | `#b996ff` | `#6d43d8` |
| `harness.usageBarTrack` | Usage のミニバー・詳細バーの溝 | `rgba(255,255,255,.085)` | `rgba(58,49,81,.11)` |
| `harness.usageBarFill` | Usage のバーの通常時の塗り（閾値超過時は `state.waiting` / `danger`） | `rgba(199,185,235,.44)` | `rgba(92,83,117,.48)` |

**意図的な同値収束（事故ではない）**: Orbe の配色は色階層が少なく、複数の semantic 名が同一値へ収束する。SSOT では別名で表現している。
`accent.focus` ＝ `accent.primary`／ `text.tertiary` ＝ `text.muted`／
`state.dormant` ＝ `text.muted`／ `surface.0` ＝ `bg.sunken`／ `editor.waitingInk` ＝ `state.waiting`。
**値だけが一致する独立トークン**: `text.mutedInactive` ＝ `kbKeyMutedText`／ `editor.text` ＝ `statusText`／ `editor.caution` ＝ `diff.modified`（dark だけ）／ `editor.whitespace` ＝ `editor.lineNumber`（dark だけ）／ `success` ＝ `state.working`／ `tint.success` ＝ `tint.working`／ dark の `danger` ＝ 端末の赤（ANSI 1）（上の収束と違い SSOT でも互いを参照せず、片方の値が動いてももう片方は追随しない）。`syntax.*` の dark は VSCode Dark Modern の実在トークン色で、5 色が端末の ANSI（§8）と偶然同値だが、端末色は別レイヤーなので参照しない。選択・俯瞰・強調の `editor.*`（selection〜minimapShadow）は VS Code Dark Modern / Light Modern の値（上書きの無いものは VS Code の既定）で、エディターの使い勝手を VS Code に揃えるために借りる。同じ意味の Orbe トークンがあるもの（git の印・キャレット・縁）はそれを使い、git の印とキャレットには VS Code の α を掛ける。
`state.waiting`（要応答・黄）と `conflict`（ANSI黄）は**別トークンとして分離**（light では偶々同値だが dark では異なる。SSOT は状態色を `StateHue` から、`conflict` を端末アンカーから別々に導く）。成否の色（`success` / `danger`）は端末の色から導かず、SSOT の `OutcomeHue` が持つ。
**反転色（`state.*Inverse`）は対テーマの状態色**＝dark/light の値を入れ替えただけ（選択タブの反転面上でコントラストを確保する仕組み）。
**light の `tab.activeText` `#f3f0fa` は `bg.base` `#fcfbfe` と別値**（on.accent の流用不可）。

### 2.2 状態の塗り・tint（事前 alpha 済み・per-theme）
選択・hover は `accent.primary` の淡塗り（テーマごとの accent 基調に α を掛けた事前合成値）。状態別 tint は件数ピル・バッジの淡塗り（各テーマの状態色の 12–14%）。

| token | dark | light | 用途 |
|---|---|---|---|
| `selectionFill` | `rgba(144,104,240,.14)` | `rgba(109,67,216,.14)` | 選択行・選択候補（タブは反転であり使わない） |
| `hoverFill` | `rgba(144,104,240,.10)` | `rgba(109,67,216,.10)` | hover |
| `tint.working` | `rgba(133,173,255,.12)` | `rgba(31,102,201,.12)` | working 件数ピル |
| `tint.waiting` | `rgba(238,194,90,.12)` | `rgba(177,123,0,.12)` | waiting |
| `tint.done` | `rgba(130,216,148,.12)` | `rgba(39,154,77,.12)` | done |
| `tint.success` | `rgba(133,173,255,.12)` | `rgba(31,102,201,.12)` | 成功の札の地（clean の merged PR 等。文字が `success` なので地も同じ色から作る） |
| `tint.red` | `rgba(209,105,105,.14)` | `rgba(180,20,74,.14)` | エラー |
| `smallPillFill` | `rgba(255,255,255,.04)` | `rgba(58,49,81,.06)` | ⌘⇧S 等のキーバッジ地 |
| `plainPillFill` | `rgba(255,255,255,.06)` | `rgba(58,49,81,.08)` | 事実だけを述べる無色チップ地（worktree パレットの掃除の `[gone]` / `prunable`） |
| `railFill` | `rgba(10,8,14,.24)` | `rgba(58,49,81,.032)` | worktree パレットの 2 ペインのカードの左レールの地（右ペインより一段沈める） |
| `scrim` | `rgba(10,8,14,.35)` | `rgba(58,49,81,.18)` | Workspace 等の通常暗幕 |
| `scrimStrong` | `rgba(10,8,14,.40)` | `rgba(58,49,81,.22)` | 設定等の強い暗幕 |

### 2.3 タイポ — サイズ＋色で階層、書体で役割
**UI 本文・プローズ＝システムサンセリフ / ターミナル・ラベル・コード・ステータス語＝monospace。** webfont なし（システムフォントのみ）。
階層はサイズと色で。weight は見出し・選択の弁別に効く箇所だけ維持する。

| token | size / weight / family | 用途 |
|---|---|---|
| `type.display` | 26 / regular / sans | ページタイトル |
| `type.title` | 14 / regular / mono | パレットのクエリ・見出し |
| `type.body` | 12.5 / regular / sans | 本文・プローズ・設定行 |
| `type.code` | 12.5 / regular / mono | コード・入力・ターミナル |
| `type.chrome` | 11 / regular / mono | TopBar・タブ・ストリップ |
| `type.workspaceName` | 12 / regular / mono | Workspace 名・パレット行の主名 |
| `type.codeSmall` | 11 / regular / mono | 版番号・補足の mono11 |
| `type.codeCompact` | 11.5 / regular / mono | 補完候補行 |
| `type.bodySmall` | 10.5 / regular / sans | 小さな補助本文 |
| `type.label` | 12.5 / medium / mono | パレット行・主ラベル |
| `type.labelStrong` | 12.5 / semibold / mono | 選択ラベル |
| `type.caption` | 11 / medium / mono | 件数・小バッジ・小ボタン |
| `type.captionDigit` | 11 / medium / mono-digit | 件数（`monospacedDigit`） |
| `type.meta` | 10 / regular / mono | 行番号・メタ・ヒント・path |
| `type.sectionLabel` | 9.5 / regular / mono | 大文字セクション見出し（uppercase は使用側 `textCase`） |
| `type.editorLead` | 13 / regular / sans | ボードの空状態の一文 |
| `type.editorDiffNotice` | 12 / regular / sans・行高 ×1.5 | 表示できない diff の理由の一文 |
| `type.editorEmptyTitle` / `editorEmptyText` | 14 / medium・12.5 / regular / sans | 本体の空・使えないときの表示の見出し・案内の一文とショートカットの行と主でないボタン |
| `type.editorEmptyButton` | 12.5 / semibold / sans | 同じ表示の主のボタン |
| `type.editorKeyCap` | 10.5 / semibold / sans | キーの札の字 |
| `type.editorTextButton` | 11.5 / regular / sans | 字のボタンの字 |
| `type.editorBarChip` / `editorBarChipFilled` | 12 / regular / mono・12 / regular / sans | 上のバーの中ほどの札・その地つきの変種（同期） |
| `type.editorBarAction` | 12 / semibold / sans | 上のバーの右端の主な操作のボタンの名前 |
| `type.editorBarFind` / `editorBarFindCount` | 12 / regular / mono・11 / regular / mono | 上のバーのファイル内検索の欄の入力・件数 |
| `type.editorDockCard` | 12 / regular / sans | 上のバーの右下の置き場の札の文（失敗の札・実行中の札の操作名）・コミットのポップアップの赤い行の文（行高 1.55） |
| `type.editorRunningProgress` | 11 / regular / mono | 実行中の札の git の進捗の行 |
| `type.editorConfirmTitle` / `editorConfirmMessage` | 14 / semibold / sans・12.5 / regular / sans | 面の中の確認の題（行高 1.45）・本文（行高 1.6） |
| `type.editorSyncCount` | 11.5 / regular / mono | Changes の上のバーの同期の先行・遅れの数 |
| `type.editorCommitPrompt` / `editorCommitMessage` | 13 / semibold / mono・12.5 / regular / sans | コミットのポップアップの記号「❯」・メッセージ欄（行の高さ 20） |
| `type.editorDiffHeaderPath` / `editorDiffHeaderName` / `editorDiffHeaderBadge` / `editorDiffHeaderLines` | 12 / regular・12 / semibold・10.5 / semibold・11 / regular / mono | 差分のファイルの見出しのパス・ファイル名・状態の字・追加と削除の行数 |
| `type.editorDiffFold` | 11.5 / regular / sans | diff の畳んだ未変更行の帯の字 |
| `type.editorDiffStepTitle` / `editorDiffStepSubtitle` / `editorDiffStepTrailing` | 10.5 / semibold・10.5 / regular・10 / regular / sans | 3 層差分の重なりステップ見出しの主見出し・副題・右端注記 |
| `type.editorDiffSelectionBanner` / `editorDiffSelectionBannerPrimary` | 11.5 / medium・11.5 / semibold / sans | 行選択バナーの選択行数文言・主ボタン |
| `type.editorItemButtonPath` / `editorItemButtonName` | 12 / regular・12 / semibold / mono | 上のバーの今の項目のボタンの親のパス・名前 |
| `type.editorTag` | 10.5 / regular / sans | 状態を示す札（Tag）の字 |
| `type.editorItemListHeading` / `editorItemListCount` | 10.5 / semibold / sans・10.5 / medium / mono | 一覧の器の見出しの題・数 |
| `type.editorItemListName` / `editorItemListDirectory` / `editorItemListBadge` | 12.5 / medium / sans・11 / regular / mono・10.5 / semibold / mono | 一覧の器のファイルの行の名前・ディレクトリ・状態の字 |
| `type.editorItemListAction` / `editorItemListHint` | 12.5 / regular / sans・11 / regular / sans | 一覧の器の操作の行・下の案内 |
| `type.editorSidebarNote` | 12 / regular / sans | 左の列の、出すものが無い・表示できないときの一言 |
| `type.editorBarSwitch` | 12.5 / medium / sans | 上のバーの画面の切り替えの項目 |
| `type.editorBarCount` / `editorBarHint` | 10.5 / medium・11 / regular / mono | 上のバーの切り替えの添え字（件数・PR の番号）・⌥ 案内（「⌥ 端末を表示」／「⌥ ハーネスを表示」） |
| `type.editorCode` | 12 / regular / mono | コード本体 |
| `type.editorLineNumber` | 11 / regular / mono | 行番号 |
| `type.editorTreeRow` | 12 / regular / sans | ツリー行（Files のツリーと PR の変更ファイルの列）のファイルの名前・フォルダの連なりの前の名前・PR の「概要」 |
| `type.editorTreeFolder` | 12 / medium / sans | ツリー行のフォルダの最後の名前 |
| `type.editorTreeBadge` | 10.5 / semibold / mono | ツリー行の git の字 |
| `type.editorTreeFilter` | 12 / regular / sans | ツリーの絞り込みの欄 |
| `type.editorSearchTitle` | 12.5 / semibold / sans | 検索パネルの見出しの題 |
| `type.editorSearchField` | 12 / regular / mono | 検索パネルの入力欄 |
| `type.editorSearchOption` | 10 / regular / sans | 入力欄の右の Aa / ab / .* |
| `type.editorSearchFile` | 12 / regular / sans | 検索結果のまとまりの見出しのファイル名 |
| `type.editorSearchDirectory` | 10.5 / regular / sans | 見出しのディレクトリ |
| `type.editorSearchCount` | 9.5 / regular / sans | 見出しの件数バッジ |
| `type.editorSearchMatch` | 11 / regular / mono | 一致の行 |
| `type.editorSearchNote` | 11 / regular / sans | 件数・打ち切り・0 件・エラーの文 |
| `type.editorScmSection` / `editorScmCount` | 11 / semibold / sans・10 / semibold / mono | ソース管理の区分の見出しの名前・件数のバッジ |
| `type.editorScmFile` / `editorScmPath` / `editorScmBadge` | 12 / regular / sans・11 / regular / mono・10.5 / semibold / mono | ソース管理のファイルの行の名前・ディレクトリ・状態の字 |
| `type.editorScmNote` | 11 / regular / sans | ソース管理の注記の行（「なし」など） |
| `type.editorScmBand` / `editorScmBandCount` | 11.5 / semibold / sans・11 / regular / mono | 区分の一覧の先頭の帯の名前・ファイル数 |
| `type.editorScmDirectory` | 11 / regular / sans | PR のパネルの行の控えめな字 |
| `type.editorScmCommit` | 12 / regular / sans | グラフのコミットの題 |
| `type.editorScmRef` / `editorScmBranch` | 9・11 / regular / mono | グラフの ref の札・ブランチの行 |
| `type.editorScmMore` | 11.5 / regular / sans | グラフの「さらに表示」 |
| `type.editorSidebarTab` / `editorSidebarTabCount` | 12.5・10.5 / medium / sans・mono | 左の列のタブ（ソース管理と PR のパネル）の題と数 |
| `type.editorPrCommitTitle` | 12.5 / regular / sans | PR のパネルのコミットの題 |
| `type.editorPrCount` / `editorPrCommitMeta` / `editorPrProgress` | 10.5 / regular / mono | PR のパネルのコメントの数・コミットのメタの行・進み具合 |
| `type.editorPrOverviewTitle` | 24 / semibold / sans（行高 1.25・字間 −.015em） | PR の概要の題 |
| `type.editorPrOverviewMeta` / `editorPrOverviewPill` / `editorPrOverviewLines` | 11.5・11・11 / regular・semibold・regular / mono | PR の概要の頭の行とブランチの行・状態の札・追加と削除の行数 |
| `type.editorPrSection` / `editorPrSectionCount` / `editorPrSectionNote` | 12.5 / semibold / sans・11 / medium / mono・11.5 / regular / sans | PR の概要の区分の見出し・その数・右端の字 |
| `type.editorPrStatusRow` / `editorPrStatusLabel` / `editorPrStatusValue` / `editorPrStatusStrong` / `editorPrReviewerState` | 12.5・11.5・12.5・12.5・11.5 / regular・regular・semibold・medium・regular / sans | PR の概要の状態の表の行・項目名・値・チェックの名前・レビュアーの札の状態 |
| `type.editorPrTodoText` / `editorPrTodoAuthor` / `editorPrTodoPlace` / `editorPrTodoAvatar` | 13・13 / regular・semibold / sans・11 / regular / mono・11 / semibold / sans | PR の概要の未解決のスレッドの行の本文・書いた人・場所と時刻・頭文字の丸 |
| `type.editorPrAvatar` | 9 / semibold / sans | 頭文字の丸 |
| `type.editorPrThreadHead` / `editorPrThreadBody` / `editorPrReplyField` | 11.5・12.5・12 / regular / sans | スレッドの頭とメタの行と置き場所の文・本文（行高 1.6）・返信欄と新しいコメントの欄（行 18） |
| `type.editorPrThreadAuthor` / `editorPrThreadAvatar` | 11.5・10.5 / semibold / sans | 書いた人・アバターの頭文字 |
| `type.editorPrThreadPending` / `editorPrThreadHint` | 11・11 / medium・regular / sans | 頭の「未送信」と未送信のレビューへの案内・すぐ公開する返信の案内 |
| `type.editorPrThreadCode` | 11.5 / regular / mono | インラインコードとコードブロック |
| `type.editorPrThreadButton` / `editorPrThreadPrimaryButton` / `editorPrThreadKeyCap` | 11.5・11.5・9.5 / regular・semibold・semibold / sans | 欄のボタン（主ボタンは semibold）・主ボタンの中のキーの札 |
| `type.editorPrThreadBand` | 11.5 / regular / sans（行高 1.5） | スレッドの箱の下端の帯 |
| `type.editorPrEditField` | 12.5 / regular / sans | 編集の欄（行 20） |
| `type.editorPrSuggestionHead` | 10.5 / regular / mono | 提案の枠の頭 |
| `type.editorPrPopupHeading` | 10.5 / semibold / sans | レビューのポップアップの区分の見出し（数を含む） |
| `type.editorPrPopupField` | 12.5 / regular / sans（1 行の高さ 20） | レビューのポップアップの全体へのコメント欄 |
| `type.editorPrPopupRow` / `editorPrPopupRef` | 12・11.5 / regular / sans・mono | 未送信のコメントの行の本文とその場所の札 |
| `type.editorPrPopupEvent` / `editorPrPopupEventSelected` | 12 / regular・semibold / sans | 種類（選んだ種類は semibold） |
| `type.browserURL` | 12 / regular / mono | ブラウザ URL 欄の表示・入力 |
| `type.browserPeekPill` | 11 / regular / mono | 全面ブラウザ Peek ピルの文言 |
| `type.browserSnapBadge` | 11 / regular / mono | ブラウザ幅ドラッグ中のスナップバッジ |
| `type.browserSidebarSpaceTitle` | 13 / semibold / sans | サイドバーヘッダのスペース名 |
| `type.browserSidebarMeta` | 10 / regular / mono | サイドバーのローカルタグ・セクション見出し・整理ボタン |
| `type.browserSidebarProfilePill` | 10.5 / regular / mono | プロファイルピル・ポップオーバー補足・新タブ相対時刻 |
| `type.browserSidebarTab` | 12.5 / regular / sans | サイドバータブ行・ポップオーバー項目・新タブ最近閉じたタブ行 |
| `type.browserSidebarAction` | 12 / regular / sans | サイドバー `+ 新しいタブ` 行・ポップオーバー副ボタン |
| `type.browserPopoverTitle` | 12 / semibold / sans | ポップオーバー見出し・フォーム保存ボタン |
| `type.browserPopoverSection` | 9.5 / regular / mono | ポップオーバー小セクション見出し |
| `type.browserSidebarFavLabel` | 9.5 / regular / sans | Favorites タイル下の短いラベル |
| `type.browserSidebarChip` / `browserSidebarFavChip` | 9.5・10.5 / bold / sans | モノグラムチップ（17×17 行用 / 20×20 Favorites・24×24 新タブ用） |
| `type.browserLocalBadge` | 8.5 / bold / mono | ローカルスペース角丸バッジの文字 |
| `type.browserSwitcherLocal` | 11.5 / medium / mono | 下端スペース切替バーのローカルスペース名 |
| `type.browserNewTabInput` | 13.5 / regular / mono | 新タブ中央 URL 入力欄 |
| `type.browserNewTabTile` | 11 / regular / sans | 新タブクイックアクセスタイルラベル |
| `type.browserConsoleBadge` | 9.5 / semibold / mono | Console 赤エラー件数バッジ |
| `type.browserConsoleLog` | 11.5 / regular / mono | Console / Network ログ本文・評価欄 |
| `type.browserConsoleTab` | 11.5 / regular / sans | Console タブ・フィルタ・小ボタン |
| `type.browserZoomValue` | 11 / medium / mono | 表示倍率セグメントの数値 |
| `type.browserDialogTitle` | 13 / semibold / sans | ビュー内 JS ダイアログ見出し |
| `type.browserHandoffTitle` | 16 / semibold / sans | 外部転送案内カード見出し |
| `type.browserHandoffBadge` | 10.5 / medium / mono | 外部転送案内カードバッジ |
| `type.browserLiveHost` | 10.5 / semibold / mono | LIVE カードのホスト:ポート表記 |
| `type.browserLiveCount` | 9.5 / medium / mono-digit | 下端ローカルスペースボタンの LIVE 稼働件数 |
| `type.harnessMeta` | 10.5 / regular / mono | メタ行・完了メタ行・ログ補足・diff 行番号と省略行 |
| `type.harnessBreadcrumb` | 11.5 / regular / sans | パンくずバーの祖先ノード・休止表記・右端ヒント |
| `type.harnessBreadcrumbCurrent` | 11.5 / medium / sans | パンくずバーの現在ノード名 |
| `type.harnessUserBody` | 13.5 / medium / sans（行高 1.56） | 利用者・親依頼の発話カード本文 |
| `type.harnessUserPrompt` | 13 / semibold / mono | 発話先頭のプロンプト記号 ❯ |
| `type.harnessUserSkill` | 12 / medium / mono | 発話先頭の /skill タグ |
| `type.harnessAssistantBody` | 13.5 / regular / sans（行高 1.68） | Assistant Markdown 本文 |
| `type.harnessAssistantBodyStrong` | 13.5 / semibold / sans | Assistant Markdown 太字・見出し |
| `type.harnessAssistantCode` | 11.5 / regular / mono | Assistant 本文内のインラインコード・コードブロック |
| `type.harnessThought` | 11.5 / regular / mono | 思考出力 ✻ 行 |
| `type.harnessLogRow` | 11.5 / regular / mono | 1 行折りたたみログ行 |
| `type.harnessLogAction` | 10.5 / regular / sans | 1 行ログの開く操作語 |
| `type.harnessLogBodyCode` | 11 / regular / mono | 展開ログのコード・出力・diff 本文 |
| `type.harnessLogBodyProse` | 12 / regular / sans | 展開ログのプローズ本文 |
| `type.harnessDiffSign` | 11 / semibold / mono | 展開 diff の + / - 記号 |
| `type.harnessStateTitle` | 14 / semibold / sans | 状態パネル見出し |
| `type.harnessStateBody` | 12.5 / regular / sans | 状態パネル案内本文 |
| `type.harnessButton` | 11.5 / regular / sans | 状態パネル・バナー・確認カードの副ボタン |
| `type.harnessButtonPrimary` | 11.5 / semibold / sans | 状態パネル・バナー・確認カードの主ボタン |
| `type.harnessComposerInput` | 13.5 / regular / sans（行高 `layout.harnessComposerInputLineHeight` 21） | コンポーザーカードの入力欄本文 |
| `type.harnessInquiryHeader` | 12 / semibold / sans | 確認カードの見出し |
| `type.harnessInquiryBody` | 12.5 / regular / sans | 確認カードの質問本文と選択肢名 |
| `type.harnessInquiryDescription` | 11 / regular / sans | 選択肢補足・その他入力欄・補完説明 |
| `type.harnessInquirySource` | 11.5 / regular / sans | 確認カードの発生元・種別タグ・裏稼働リンク・ヒント・切り詰め通知などの日本語補助文 |
| `type.harnessInquiryCommand` | 11.5 / regular / mono | 許可型確認カードのコマンド・確認材料 |
| `type.harnessSlashCommand` | 11.5 / medium / mono | / 補完候補のコマンド・スキル名 |
| `type.harnessToolbar` | 11.5 / regular / sans | ツールバーの日本語ラベル |
| `type.harnessToolbarMono` | 11.5 / regular / mono | ツールバーの <kind> / <model> 表示・許可型確認カードのキー案内 |
| `type.harnessToolbarBadge` | 11 / medium / sans | ツールバーの警告ピル・停止ボタン・パンくずの状態ピル |
| `type.harnessLivePhase` | 11.5 / semibold / sans | ライブキャップのフェーズ語 |
| `type.harnessLiveDetailProse` | 11 / regular / sans | ライブキャップの散文詳細（思考抜粋・案内文） |
| `type.harnessLiveDetailCode` | 11 / regular / mono | ライブキャップのツール実行詳細 |
| `type.harnessLiveElapsed` | 11 / regular / mono | ライブキャップの経過秒 |
| `type.harnessLiveChip` | 11 / regular / sans | ライブキャップの並列子チップ |
| `type.harnessPopoverField` / `harnessPopoverRow` | 12 / regular / sans | ポップオーバーの検索欄・案内文行 |
| `type.harnessPopoverRowMono` | 12 / regular / mono | ポップオーバーのモデル ID 行 |
| `type.harnessPopoverRowSub` | 10.5 / regular / sans | 行右端の補足・承認ポリシーの説明・状態帯 |
| `type.harnessPopoverSection` | 10 / semibold / mono | モデルポップオーバーの CLI 見出し |
| `type.harnessPopoverSectionMeta` | 10 / regular / mono | CLI 見出し右端の残量・切替不可の理由 |
| `type.harnessPopoverPolicyTitle` | 12 / medium / sans | 承認ポリシー行の名前 |
| `type.harnessUsageHeading` | 11 / medium / sans | Usage ポップオーバーの節見出し |
| `type.harnessUsageValue` | 11.5 / regular / mono | コンテキスト使用率 |
| `type.harnessUsageSub` | 10.5 / regular / mono | トークン数・コスト・残量 % |
| `type.harnessUsageCliName` | 11 / medium / mono | Usage ポップオーバーの CLI 名 |
| `type.harnessUsageTag` | 9.5 / regular / sans | 使用中タグ |
| `type.harnessUsageWindowLabel` | 10.5 / regular / sans | 5時間枠・週間枠の枠名 |
| `type.harnessUsageReset` | 10 / regular / mono | リセットまでの残り時間 |
| `type.harnessUsageFooter` | 11 / regular / sans | フッター帯の区切り・空表示 |
| `type.harnessUsageFooterMono` | 11 / regular / mono | フッター帯の `ctx`・`5h`・`週` と % |
| `type.harnessUsageFooterCli` | 10.5 / regular / mono | ドラフト時のフッター帯の CLI 名 |
| `type.harnessHandoffLabel` | 10.5 / regular / mono | 親 CLI 切替の境界線の見出し |
| `type.harnessHandoffDetail` | 11.5 / regular / sans | 親 CLI 切替の引き継ぎ要約 |

**tracking / line-height スカラ**（NSFont では表せず、使用側で `.tracking()` / lineSpacing 換算）:
`tracking.label` 1（大文字セクション見出し）／ `tracking.status` 0.3（ステータスストリップ）／ `tracking.key` 1（⌘H バッジ・キーバッジ・チップのキー表記）／ `line.body` 1.6（本文）／ `line.terminal` 1.55（ターミナル本文）／ `line.editorCode` 18pt（コード本体。倍率ではなく固定値）。倍率の行高は CSS の line-height と同じく、1 行目の上と最終行の下にも差の半分ずつを置く。

### 2.4 余白・角丸・線
- **spacing（2/4pt グリッド・穴なし）**: `hair 2 / tick 4 / note 6 / step 8 / beat 12 / bar 16 / span 20 / phrase 24`
- **radius**: `xs 3`（単独タブの器）/ `sm 4`（バッジ・キーヒント・タブグループの器・`worktree` ボタン）/ `row 8`（リスト行・小コントロール）/ `md 10`（入力・小パネル）/ `card 12`（カード・設定行）/ `lg 16`（パネル・オーバーレイ）/ `pill 999`（カウントピル・トグル）
- **stroke**: `hairline 1`（罫線・枠）/ `focusRing 2`（フォーカスリング）
- **layout（エディター面の骨）**: `editorBar 36`（上のバー。下端の hairline 1 を含む）/ `editorSidebar 264`（左の列の標準の幅。ドラッグで可変・境のダブルクリックで戻る。右の hairline 1 はこの外側に足す）/ `editorSidebarMinWidth 180`・`editorSidebarMaxWidth 480`（左の列の幅の下限と上限。hairline を含まない）/ `editorBodyMinWidth 160`（本体に残す最低幅。狭い面で左の列の表示幅を切り詰める規則と、ドラッグで広げられる左の列の幅の上限に使う）/ `editorSidebarHandle 7`（境の当たり。hairline と左右 3 ずつ）/ `editorResizeHighlight 2.5`（境の中央に重ねる `accent.primary` の線の幅。hairline 1 と左右 0.75 ずつ。左の列の境と並列の diff の境で、当たりにポインタが載っている間とドラッグ中に重ねる。現れ方に動きは付けない）/ `editorDiffDividerHandle 9`（並列の diff の左右の面の境の当たり）/ `editorKeyCap 18`・`editorKeyCapPadX 4`・`editorKeyCapRadius 5`・`editorKeyCapGlyph 12`（キーの札の高さと最小幅・左右の余白・角丸・中の印）/ `editorTextButton 22`・`editorTextButtonPadX 7`・`editorTextButtonRadius 6`・`editorTextButtonGlyph 14`・`editorTextButtonGap 5`・`editorTextButtonKeyGap 11`（字のボタンの高さ・左右の余白・角丸・印・印と字の間・字とキーの札の間）/ `editorItemButton 26`・`editorItemButtonPadX 8`・`editorItemButtonRadius 7`・`editorItemButtonGap 6`・`editorItemButtonCaret 14`（今の項目のボタンの高さ・左右の余白・角丸・中の間・▾）/ `editorItemDot 7`（未保存・ディスクが変わったの丸）/ `editorFieldRadius 7`・`editorFieldPadLeading 8`・`editorFieldPadTrailing 4`・`editorFieldGap 6`・`editorFieldGlyph 14`・`editorFieldFocusStroke 1.5`（入力欄の枠の角丸・左右の余白・中の間・虫眼鏡・フォーカスの枠）/ `editorTagPadX 6`・`editorTagPadY 1`・`editorTagRadius 4`（Tag の余白と角丸）/ `editorItemListWidth 420`・`editorItemListRow 26`・`editorItemListPad 5`・`editorItemListRowRadius 6`・`editorItemListRowPadX 8`・`editorItemListRowGap 8`・`editorItemListActionPadX 10`・`editorItemListMark 16`・`editorItemListMarkGlyph 10`・`editorItemListBadge 12`・`editorItemListFooter 34`・`editorItemListHintGap 14`・`editorItemListBottom 12`（一覧の器の幅・行・内側の余白・選択とホバーの角丸・行の余白と間・操作の行の余白・右の印の枠と ×・状態の字の列・下の案内の高さと間・面の下に残す余白）/ `editorRow 20`（ツリーの行。Files のツリーと PR の変更ファイルの列）・`editorTreeTopPad 8`・`editorTreeField 26`・`editorTreeFieldGap 4`（エクスプローラーの上の行の余白と絞り込みの欄・欄とツールの間）・`editorTreeInset 6`・`editorTreeRowRadius 6`・`editorTreeRowLeading 4`・`editorTreeRowTrailing 8`・`editorTreeIndent 12`・`editorTreeTwistie 16`・`editorTreeChevron 12`・`editorTreeTwistieGap 2`・`editorTreeIconGap 5`・`editorTreeDotGap 8`・`editorTreeBadge 12`（ツリーの行の一覧の左右の内側・行の地の角丸・行の左と右の余白・字下げ 1 段・シェブロンの枠と、その中のシェブロンと枠の右の空き・アイコンの右・開いている印の丸の右端から git の字の列まで・git の字の列。並びは §5 の Explorer）/ `editorFileIcon 13`（ファイルとフォルダのアイコン。ツリー・上のバー・一覧の器・ソース管理・検索結果の行）/ `editorLineNumberGutter 50`（行番号の列。桁が増えれば広がる最小幅）/ `editorMarkGutter 19`（git の印の列）/ `editorScrollbar 14`（本体の右端の縦スクロールバー）/ `editorHorizontalScrollbar 12`（本文の区画の下端の横スクロールバー）/ `editorSidebarScrollbar 10`（左の列の一覧——エクスプローラーのツリー・検索結果・ソース管理の列——の縦のつまみ）/ `editorMinimapMaxWidth 120`（その左のミニマップの幅の上限。幅は本文の幅から計算する）/ `editorMinimapHiddenWidth 1080`（エディター面の幅がこの値以下の間は、Files の文書にミニマップを出さない）。検索パネル: `editorSearchHeader 38`・`editorSearchHeaderLeading 12`・`editorSearchHeaderTrailing 8`・`editorSearchHeaderGap 6`（見出しの高さ・左右の余白・部品の間）/ `editorSearchField 28`（入力欄）・`editorSearchFieldBottom 6`（入力欄の下）・`editorSearchSummaryTop 4`（件数の文の上）/ `editorSearchOption 20`（オプションの角）/ `editorSearchRow 20`（結果の行。まとまりの見出しも一致も同じ）/ `editorSearchMatchIndent 40`（一致の行の左）/ `editorSearchCountWidth 18`・`editorSearchCountHeight 16`（件数バッジ）/ `editorSearchChevron 10`（見出しのシェブロン）/ `editorProgressLine 2`（検索中・ソース管理の実行中の札の線）。ソース管理パネル: `editorScmRow 22`（グラフの行——ブランチ・コミット・さらに表示）/ `editorScmTool 20`・`editorScmGlyph 13`・`editorScmToolGap 1`（タブの行のツール——再読込と「…」——とその印と間）/ `editorScmRef 15`（ref の札）/ `editorScmDot 7`・`editorScmDotColumn 16`（コミットの点とその列）/ `editorScmListInset 6`・`editorScmGraphTop 4`・`editorScmAllGap 3`・`editorScmAllGlyph 14`（変更の列の行の左右の余白、グラフの列の上の余白、「すべての変更」の行の下の間隔と印の寸法）/ `editorScmSectionHead 22`・`editorScmSectionGap 1`・`editorScmSectionSpace 7`・`editorScmSectionLeading 8`・`editorScmSectionTrailing 4`・`editorScmSectionNameGap 6`（区分の見出しの高さ・下の間隔・「変更」の見出しの上の間隔・左右の余白・名前とバッジの間）/ `editorScmCountMin 17`・`editorScmCountHeight 15`・`editorScmCountPadX 5`（件数のバッジ）/ `editorScmBulkWidth 21`・`editorScmBulkHeight 20`・`editorScmBulkGlyph 15`（一括操作のボタン）/ `editorScmFilePadX 8`・`editorScmFileGap 6`・`editorScmRowButton 20`・`editorScmRowGlyph 14`・`editorScmRowButtonGap 2`・`editorScmBadgeGap 4`・`editorScmBadge 12`（ファイルの行の余白・間・操作のボタンと印と間・状態の字の列）/ `editorScmNote 25`・`editorScmNoteTop 5`・`editorScmNoteLeading 14`（注記の行）/ `editorScmBand 30`・`editorScmBandLeading 14`・`editorScmBandTrailing 12`・`editorScmBandGap 8`・`editorScmBandGlyph 12`（区分の一覧の先頭の帯）/ `editorSidebarTab 24`・`editorSidebarTabPadX 9`・`editorSidebarTabRadius 6`・`editorSidebarTabGap 2`・`editorSidebarTabsTop 8`・`editorSidebarTabsPadX 8`・`editorSidebarTabsBottom 6`（左の列のタブとタブの行の余白）。エディター面の半透明面の light 換算は `opacity.editorSunkLight 0.3` / `editorFillLight 0.6` / `editorHairlineLight 1.4`。差分のファイルの見出しは `opacity.editorDiffHeaderGround 0.10`（`surfaceInk` の α）・`editorDiffHeaderLine 0.14`・`editorDiffHeaderDivider 0.15`（hairline の α）、全ステージ済み面・見出し右端アイコンボタン・進捗リングは `layout.editorDiffHeaderActionGap 4`・`editorDiffHeaderActionDividerInset 3`・`editorDiffHeaderIconButtonWidth 24`・`editorDiffHeaderIconButtonHeight 22`・`editorDiffHeaderIconButtonRadius 5`・`editorDiffHeaderIconGlyph 15`・`editorDiffHeaderProgressBox 20`・`editorDiffHeaderProgressTrailing 2`・`editorDiffHeaderProgressSize 16`・`editorDiffHeaderProgressRadius 5.5`・`editorDiffHeaderProgressTrackStroke 2`・`editorDiffHeaderProgressFillStroke 2.2`、`opacity.editorDiffHeaderStagedMix 0.14`・`editorDiffHeaderStagedLine 0.34`・`editorDiffHeaderButtonHover 0.10`・`editorDiffHeaderStageFill 0.08`・`editorDiffHeaderStageHover 0.26`・`editorDiffHeaderStagedHoverBorder 0.45`・`editorDiffHeaderDiscardIcon 0.72`・`editorDiffHeaderDiscardHover 0.16`・`editorDiffHeaderProgressTrack 0.18`。操作ガターと変更行選択・選択バナーは `layout.editorDiffActionGutter 52`・`editorDiffGutterButtonWidth 20`・`editorDiffGutterButtonHeight 18`・`editorDiffGutterButtonGap 4`・`editorDiffGutterButtonRadius 4`・`editorDiffGutterIcon 14`・`editorDiffSelectionBanner 32`・`editorDiffSelectionBannerPadX 14`・`editorDiffSelectionBannerGap 8`、`opacity.editorDiffStagedHunk 0.024`・`editorDiffGutterStagedFill 0.14`・`editorDiffGutterSelectedFill 0.22`・`editorDiffGutterAccentLine 0.28`・`editorDiffGutterResizeHighlight 0.55`・`editorDiffGutterStageFill 0.09`・`editorDiffGutterStageBorder 0.08`・`editorDiffGutterDiscardIcon 0.72`・`editorDiffGutterDiscardHover 0.16`・`editorDiffGutterUnstageHoverMix 0.28`・`editorDiffGutterUnstageHoverBorder 0.55`・`editorDiffNumberSelectHover 0.14`・`editorDiffSelectedRowOverlay 0.16`・`editorDiffSelectionBannerMix 0.18`・`editorDiffSelectionBannerLine 0.45`。3 層差分の重なりステップ見出しと縦バーは `layout.editorDiffStepCap 20`・`editorDiffStepBar 3`・`editorDiffStepLeading 16`・`editorDiffStepTrailing 12`・`editorDiffStepGlyph 12`・`editorDiffStepGlyphStroke 1.8`・`editorDiffStepGlyphGap 6`・`editorDiffStepSubtitleGap 8`・`editorDiffStepDashOn 3`・`editorDiffStepDashOff 3`、`opacity.editorDiffStepStagedGroundLight 0.065`・`editorDiffStepStagedGroundDark 0.075`・`editorDiffStepStagedCapLight 0.12`・`editorDiffStepStagedCapDark 0.13`・`editorDiffStepStagedLine 0.26`・`editorDiffStepStagedRow 0.10`・`editorDiffStepUnstagedCap 0.035`・`editorDiffStepUnstagedBar 0.22`。キーの札の地は `opacity.editorKeyCap 0.07`、字のボタンの地は `opacity.editorTextButtonFill 0.08`・`editorTextButtonFillHover 0.12`、今の項目のボタンの地と枠は `opacity.editorItemButtonFill 0.06`・`editorItemButtonBorder 0.05`・`editorItemButtonOpen 0.11`、Tag の枠は `opacity.editorTag 0.2`、入力欄の枠の地は `opacity.editorFieldFill 0.055`、ツリーの開いている行の地と枠は `opacity.editorTreeOpen 0.06`・`editorTreeOpenBorder 0.05`（どれも `surfaceInk` の α）。入力欄の枠のフォーカスの枠は `opacity.editorFieldFocus 0.55`（`accent.primary` の α）。ツリーの行のホバーの地は `opacity.editorTreeHover 0.045`（塗りの α。light ×0.6）、字下げの線は `opacity.editorTreeGuide 0.08`（hairline の α）。一覧の器の行のホバーの地と右の印の枠のホバーの地は `opacity.editorItemListHover 0.045`・`editorItemListMarkHover 0.10`（塗りの α。light ×0.6）。上のバーの共通の部品・大きい字のボタン・置き場・面の中の確認の寸法と α は §5 の Editor bar・Large button・Editor dock・Editor confirm に書く（`layout.editorBar…`・`editorLargeButton…`・`editorDock…`・`editorPopup…`・`editorCard…`・`editorRunning…`・`editorConfirm…`、`opacity.editorBar…`・`editorLargeButtonKeyCap`・`editorPopupTint…`・`editorFailureBorder`・`editorCardCloseHover`）。
- elevation（面の影）は `DesignTokens+Glass.swift` が所有。本書・`tokens.json` は再定義しない。

### 2.5 モーション（拍）
遷移は **3 段＋instant** に固定。標準イージング `cubic-bezier(0.2, 0, 0, 1)`（ease-out 寄り）。
ループ3種は状態表現の定常アニメ。

| token | 値 | 曲線 / 用途 |
|---|---|---|
| `instant` | 0 | 矢印ナビ・パレット表示（一瞬） |
| `quick` | 120ms | hover・下線・フォーカスリング・エディター面の透かしの出入り |
| `base` | 180ms | パネルのスライド・エディター面の開閉のフェード |
| `slow` | 240ms | バッジフェード・エディターのなめらかなスクロール |
| `spin` | 1.6s | working スピナー（linear infinite・rotate360） |
| `float` | 2.6s | waiting 浮遊（ease-in-out infinite・translateY `floatOffset` -1） |
| `blink` | 1.1s | 点滅（0–55% 表示 / 56–100% 非表示） |
| `editorSliderFadeIn` | 100ms | ミニマップの帯が現れる・消える、スクロールバーのつまみが現れる（linear） |
| `editorScrollbarFadeOut` | 800ms | つまみが消える（linear）。スクロールが止まって `editorScrollbarHideDelay` 500ms 後に始まる |
| `editorPrThreadHighlight` | 2s | 見せるよう頼まれた PR のスレッドを強調しておく時間 |
| `harnessLiveSheen` | 2.4s | ハーネスのライブキャップ上端 2px ラインを流れる光流の周期（linear infinite） |

> リズム規律: 同種の遷移に別々の時間を使わない。`reduce motion` 環境では遷移は `instant`・ループは停止（スピナーは静的な 3/4 円弧のまま残り、形で working と判別できる）。

---

## 3. アクセシビリティ契約（全コンポーネント共通・最優先）

**色だけに意味を持たせない。** 意味は必ず 形・記号・位置・文字 のいずれかでも伝え、色は補強に回す。

- **成功＝青（`success`）＋ レ点／エラー＝赤（`danger`）＋ 警告の印。** 成否の色も赤と緑に頼らない。成功の青は実行中の青（`state.working`）と同じ値で、git の追加の青（`diff.added`）とも近いので、形と語で見分ける（成功はレ点、または札の語と淡い地。実行中は円弧、または地のない語。札で出す CI の実行中は青を使わず無彩の札にする。git の追加は ＋ と A）。
  - 成否を告げる印は、完了の緑（`state.done`）で描かない。
- **git の色は赤と緑に頼らない**: 追加＝青（`diff.added`）・削除＝オレンジ（`diff.removed`）・変更＝黄（`diff.modified`）。赤と緑を見分けにくい人でも区別できるため。ガター・diff・バッジは形（記号 ＋ / −・削除の三角・バッジの字）でも区別する。例外として、ガターの追加と変更（同じバー）と、俯瞰（ミニマップ・スクロールバー）の git の印 3 種は、同じ形で色だけで分ける——どちらも変化のある位置を示す補助で、一次情報は本文そのものだから（ガターの削除は三角で形も違う）。
  - 使い分け: git の変化の種類（ガター・バッジ・diff の行・印・件数）は `diff.*`、成否・CI・PR の状態・診断は `success` / `danger`、git 以外の注意の黄は `editor.caution` を使う。diff の字に専用の色は持たず、どの行も普通のファイルと同じ構文色で描き、追加・削除は行の地と先頭の ＋ / − で見分ける（VS Code と同じ）。
- **エージェント状態はグリフ形＋動きが一次情報。** 4状態すべてが固有の形（円弧・吹き出し・チェック・zzz）を持ち、色情報を除いても判別できる。横断ロールアップは常に件数（数字）を併記。
- **コントラスト**: テキスト階層は背景に対し WCAG AA（本文 4.5:1 / 大字 3:1）。`text.muted` は補助情報専用、本文に使わない。
  - エディター面は、控えめな字と印を `editor.muted`、待ちの字と印を `editor.waiting`、待ちの色の地と枠を `editor.waitingInk` で描き、`text.muted`・`state.waiting` を直接使わない。light の `editor.muted`・`editor.waiting` は、`bg.base` の地に対して 4.5:1 を超える濃さに上げてある（左の列のように `bg.base` に色を重ねた地は含まない。面の外の同じ役割の色は変えない）。字と印か地と枠かは、何を描くかで決める（薄めて描く行番号や押せないツールの印は字と印、薄めずに塗る送信ボタンの地は地）。
- **例外**: 窓が main でない間の退いた姿の chrome の文字（§5.1）は AA を下回ってよい——裏にあるときは読みやすさより退くことを優先する。前面に戻れば即座に前面の姿に戻る。

---

## 4. エージェント状態の言語

確定配色の温度分け——自分の出番=電紫 accent、waiting=黄、done=green、idle/dormant=無彩グレー。working=青（accent と別色相に分離）。
グリフは自作アイコン（形状の正は `Sources/Orbe/DesignSystem/StatusGlyph.swift`）。ここでは色・形・意味を規定する。

| 状態 | 色 | 形 | 意味 / 出方 |
|---|---|---|---|
| working | `state.working`（青） | 3/4 円弧・`spin` スピナー | 実行中。タブにグリフ、ストリップに件数 |
| waiting | `state.waiting`（黄） | 吹き出し・`float` 浮遊 | ユーザー入力待ち。最優先で気づかせる |
| done | `state.done`（green） | チェック入り角丸四角（rect 8×8 rx1.5 塗り＋check 線 `checkStroke`・width 1.3・round・opacity .7）・静止 | 完了。見ているタブでは idle へ消費 |
| idle | `state.idle`（グレー） | zzz（大/中/小 3 本の折れ線 z・stroke 1.1/0.9/0.75・round）・静止 | 休止。タブでは非表示・ストリップと一覧にのみ計上 |
| dormant | `state.dormant`（muted） | zzz（idle と同形） | 休眠 agent。減光（`Opacity.dormant`） |

**ステータスストリップ（TopBar 右端の横断ロールアップ）**: mono 11・tracking 0.3。
項目＝グリフ(10px 状態色)＋gap 5＋件数（`statusText`・opacity .95）。**ラベル文字は持たない（グリフ＋数字のみ）**。
項目間 gap 10、項目の間に区切り線（幅1×高10 の `stripDivider`）。件数 0 の状態は非表示。

---

## 5. コンポーネント契約（色と意味のレベル）

本書は color と意味の契約＋主要寸法に留める（実装の画素は各コンポーネントが持つ）。

- **選択の示し方**: リスト行の選択は **tint 背景**（`selectionFill`。エディター面の一覧は `editor.listSelection`）。タブの選択のみ**前景色反転**（§5.1）。**選択を左バーで示さない**（Completion も例外にしない）。下線・太字による選択弁別も持たない（タブ行の左 3px バーは選択ではなく worktree の識別色で、意味が別）。
- **Tab（セグメント）**: タブ行（高さ 28・padding 上下 3・左右 5（＝gap）・gap 5・地 `tab.rowBg`）の中の器。**面を持つのはグループ（同じ worktree のタブ 2 枚以上の連）だけ**——地 `tab.groupBg` に `worktree.tint` を重ね・radius 4・クリップ、器の**外側**に 1px の `worktree.frame` の枠（幅の取り分に含まれず gap に重なる）、左端に識別色バー 3px（縦いっぱい）、各セルの左に hairline `tab.divider` の区切り線（先頭セルを含む・選択セルでも残る）。1 枚の連は単独タブの器で、地 `tab.segBg`・radius 3 だけを持ち、枠・バー・区切り線を持たない。
- **連内「＋」**: 選んでいるタブの連の器の中身の最後に置く。幅 22（タブの高さ）・縦いっぱい・左に hairline `tab.divider` の区切り線（1 枚の連でもこの線だけは持つ）。線画の「＋」10pt 角・線幅 1.5・丸端・`text.muted`。ポインタが乗っている間とメニューが開いている間は地 `surfaceInk` 8%・`text.primary`。窓が main でない間も変えない。
- **タブ追加メニュー**: 器は `GlassPanel(.popup)`（radius 10）・幅 196・内側の余白 4。見出し＝高さ 20・左右 8・9.5pt mono weight 500・`text.muted`・末尾省略。行＝高さ 24・左右 8・radius 6・間隔 7。選んでいる行は地 `selectionFill`・文字 `text.primary`、ほかは `text.secondary`（既定の agent の行だけ `text.primary`）。行の頭 11pt 角——既定の agent は 4.5pt の点 `accent.bright`、shell は端末の線画、「会話を再開」は履歴の線画（いずれも `text.muted`、選んでいる間 `text.secondary`）。既定の agent の名前の右に「既定」の札（Palette の札）。行の末尾は既定の agent `⌘⇧C`・shell `⌘T`・「会話を再開」 `⌘⇧T`（meta 10pt・`text.muted`・字間 0.4）、既定でない agent は選んでいる間だけ「既定に」（9.5pt・`text.muted`、ポインタで地 `surfaceInk` 8%・`text.primary`）。復元可能な履歴が 0 件の間、「会話を再開」行は全体を `Opacity.disabled` で減光し選択・操作不可とする（末尾の `⌘⇧T` は残す）。agent の行と shell の行の間（agent があるとき）、および shell の行と「会話を再開」行の間に 1px `surface1`（上下 3・左右 4）。フッター＝上に 1px `surface1`・余白 上 5 左右 8 下 2・meta 10pt・`text.muted`・間隔 10（「↵ 開く」「esc 閉じる」）。置き場所は左端を連内「＋」の左端に、上端をタブ行の下端から 4 下に合わせ、窓の左右端から 8 を保って内側へずらす。
- **Tab のセル**: padding 横8・グリフとタイトルの間 6・幅は床40〜上限140（超える名前は末尾省略）。非選択＝地なし（器の地が透ける）・文字 `text.secondary`（idle/dormant/なしも同じ）・状態グリフ 12px（working は stroke 1.6。idle は非表示）。**選択＝地 `text.primary`（前景色反転。区切り線を持つセルでは左 1px を空けて線を残す）・文字 `tab.activeText`・グリフ＝`state.*Inverse`（対テーマ状態色）**、done の check 線のみ `text.primary`。タブ背景を状態色で塗らない。窓が main でない間は反転しない（§5.1）。
- **TopBar 設定歯車**: TopBar 右端（ステータスストリップの右・間隔 `Space.beat` 12）に常設するアイコンボタン。当たり 20×20・`MarkGlyph(.gear)` 13pt・radius `sm`（4）。素は地なし・印 `text.muted`（窓が main でない間は `text.mutedInactive`）、ホバーで地 `surfaceInk` 8%・印 `text.primary`。押してもフォーカスを取らない。固定ツールチップ `設定 (⌘,)` / `Settings (⌘,)`。
- **Palette row**: default＝`text.secondary`（workspace 行の名前＝最優先状態の色）。hover＝`hoverFill`＋`text.primary`。selected＝`selectionFill` 地。dormant＝`Opacity.dormant`。タスク画面の表だけは、選んでいる行も減光する（減光は行の中身だけに掛け、選択の地は満の濃さのまま）——space で完了にした結果を、選んだまま確かめるため。情報行＝`text.muted`・選択不可。そのうち直前の操作が失敗した理由を述べる行だけ `danger`（§3）——中立な補足と同じ弱さで出さない。行= padding 5×10・radius 8。workspace 行の右詰め＝状態別カウントピル（padding 1×7・radius pill・地 tint .12・文字 状態色・グリフ 9px）。
- **Palette セクション見出し**: パレット一覧の区分見出し行（`sectionHeader`）。`type.sectionLabel`（9.5pt mono。カテゴリ見出しは大文字化、ファイル名等は元の大小文字を維持）・字間 `tracking.label`（1）・`text.muted`・選択不可（↑↓・⌘↑↓ で飛び越える）。padding 上 4（先頭行）/ 10（2 番目以降）・下 2・左右 10。
- **Button**: primary（主 CTA）＝塗り `accent.primary`・文字 `on.accent`・radius `md`。secondary＝塗りなし・文字 `accent.primary`・枠 1px `surface.1`・hover で `hoverFill`。disabled＝`Opacity.disabled`。
- **Search field**（端末のスクロールバック検索のバー）: 外枠＝`bg.sunken`＋1px `surface.1`＋radius `md`。focus＝リング `accent.focus`。no-match＝`danger`。件数＝`captionDigit`。
- **Field frame**（エディター面の 1 行の入力欄の枠。ツリーの絞り込みの欄・上のバーのファイル内検索の欄・検索パネルの入力欄が使う）: 左から虫眼鏡（`layout.editorFieldGlyph` 14・stroke 1.4・`editor.muted`）・中身・右の添え物（件数やオプションのボタン。無くてよい）を間 `layout.editorFieldGap` 6 で並べ、padding 0 `layout.editorFieldPadTrailing` 4 0 `layout.editorFieldPadLeading` 8。高さは使う側が決める（26 か 28）。地 `surfaceInk` `opacity.editorFieldFill` .055・radius `layout.editorFieldRadius` 7。フォーカスがある間は内側に `accent.primary` `opacity.editorFieldFocus` .55 の枠（`layout.editorFieldFocusStroke` 1.5）。入力・フォーカスの持ち方・キーは使う側が持つ。
- **Focus / active tab**: アクティブタブの端末は 2px 内側リング `accent.focus`。カーソル点滅と併走。
- **Onboarding**: waiting＝`text.muted`。installing＝スピナー（`accent.primary`）。done＝`✓` `success`。failed＝`✗` `danger`＋再試行 secondary。skipped＝`text.muted`・取り消し線。
- **Code view**（エディター面の文書）: 俯瞰（ミニマップ・スクロールバー・上端の影）と強調の地は、寸法を VS Code の既定、色を VS Code Dark Modern / Light Modern の値（§2.1）に揃える。本文 `type.editorCode`・行高 `line.editorCode` 18・上余白 4・素の文字 `editor.text`・役割ごとに `syntax.*`。行番号ガター幅 50・右寄せ・右余白 8・`type.editorLineNumber`・`editor.lineNumber`、その右に git ガター 19、本文は 2 つの右端（最小 69。行番号の桁が増えれば広がる）から始まる。キャレット `accent.bright` 1.5×14。テキスト選択の地は `editor.selection`（焦点が無ければ `editor.selectionInactive`）。地は面の veil（`bg.base` × 実効不透明度）。
  - **git ガター**: 追加の行に `diff.added`、変更の行に `diff.modified` の 3px バー（列の左から 2・radius 1・α .85。続く行のバーは 1 本に繋がる）。削除はその境に `diff.removed`（α .85）の右向き三角 6×6 を中央合わせ（先頭行の上は上端から）。**追加と変更は色だけの区別**（形が同じ）——§3 の例外で、本文そのものが一次情報でガターは補助だから。削除は形も違う。
  - **空白の丸点**: 直径 2・`editor.whitespace`。行頭・行末・2 個以上の連続スペースだけ。選択の地・強調の地の上、字の下に描く（URL 下線も同じ層）。
  - **URL 下線**: ⌘ を押して URL の上にポインタがある間だけ、その URL に 1px・文字と同色・ベースラインの 3 下。指カーソルも同じ間だけ。⌘クリックで既定ブラウザ。
  - **ミニマップ**（スクロールバーの左。幅は VS Code の式で本文の幅から計算し、最大 `layout.editorMinimapMaxWidth` 120。エディター面の幅が `layout.editorMinimapHiddenWidth` 1080 以下の間は出さない）: 1 行 2pt・1 字 1pt・行の間に隙間なし。字は本文フォントを太字の trait にした字形（システムの等幅では Semibold）を 1×2（1x）/ 2×4（2x）デバイス px に縮めたものを構文の色（役割の無い字は `editor.text`）で描き、明るさの係数 dark 12/15・light 50/60。字は左 8 デバイス px から。字と装飾（git の印・一致・語の出現・選択）の全体に不透明度 .9。git の印は x 2 デバイス px・幅 2 デバイス px に `diff.added` / `diff.modified` / `diff.removed`（3 種とも同じ形で色だけの区別。§3 の例外）。検索の一致は `editor.findMatch`、語の出現は `editor.selectionOccurrence`（範囲とその行の α 半分の地）、選択は `editor.selection`。帯は `editor.minimapSlider`（帯の上 `Hover`・ドラッグ中 `Active`）でミニマップの全幅、普段は隠れホバーで現れる。本文が右に続くときは左端の外にぼかし 6 の影（`editor.minimapShadow`）。
  - **横スクロールバー**（本文の区画の下端に重なる、高さ `layout.editorHorizontalScrollbar` 12、行番号の列の右からミニマップの左まで）: 横に続く本文があるときだけ出る。つまみは縦と同じ `editor.scrollbarSlider`（上 `Hover`・ドラッグ中 `Active`）で最小の長さ 20、現れ方と消え方も縦と同じ。印は持たない。
  - **スクロールバー**（本体の右端、幅 `layout.editorScrollbar` 14）: つまみ `editor.scrollbarSlider`（つまみの上 `Hover`・ドラッグ中 `Active`）、最小の長さ 20。下に印——左 1 デバイス px と上 1 デバイス px の縁（`borderInk` .07・light ×1.4）、残りを 3 レーン: 左に git（`diff.*` α .6）、中央に検索の一致 `editor.rulerFind` と語の出現 `editor.rulerOccurrence`、全幅にキャレット（`accent.bright` α .7・高 2）。印の最小の高さ 6。つまみは印の上に重なる。git の 3 種は同じレーン・同じ形で色だけの区別（§3 の例外）。
  - **上端の影**: 先頭の行が上へ隠れている間、本文の上端（本文の幅。ミニマップには掛けない）に `editor.scrollShadow` の内側の影（CSS の `0 6px 6px -6px inset`）。
  - **強調の地**: 行の高さいっぱい・角なし、選択の地の上・文字の下。下から 現在の一致の行全体 `editor.findLine` → 選択文字列の出現 `editor.selectionOccurrence` → 語の出現 `editor.wordOccurrence` → 検索の一致 `editor.findMatch` → 現在の一致 `editor.findMatchCurrent`（不透明）。一致が 1000 件を超えると検索の一致は現在の一致の行の直上へ回る。ファイル内検索の欄は上のバーに置く（Editor bar）。
- **Key cap**（キーの札。見本の kbd）: 高さと最小幅 `layout.editorKeyCap` 18・padding 0 `layout.editorKeyCapPadX` 4・radius `layout.editorKeyCapRadius` 5・地 `surfaceInk` `opacity.editorKeyCap` .07。中身は字（`type.editorKeyCap`）か印（`layout.editorKeyCapGlyph` 12）で、色は `text.secondary`。地と中身の色は使う側が替えてよい。AppKit の描画も同じトークンを読む。
- **Text button**（字のボタン。見本の `.gb`）: 高さ `layout.editorTextButton` 22・padding 0 `layout.editorTextButtonPadX` 7・radius `layout.editorTextButtonRadius` 6。字は `type.editorTextButton`。字の前に印（任意。`layout.editorTextButtonGlyph` 14・色は字と同じ・間 `layout.editorTextButtonGap` 5）、字の後ろに Key cap（任意。間 `layout.editorTextButtonKeyGap` 11。色は Key cap の既定）。幅は中身で決まり、縮まず・折り返さず・省略しない。素の姿は地なし・字 `text.secondary`、ホバーで地 `surfaceInk` `opacity.editorTextButtonFill` .08・字 `text.primary`。地つきの変種（見本の `.gb.s`）は地 .08・字 `text.primary`、ホバーで地 `opacity.editorTextButtonFillHover` .12。押せない姿は全体を `Opacity.disabled` に薄め、ホバーしても姿を変えない。押してもフォーカスを取らない。ツールチップと VoiceOver の名前は字（別の文言を渡したときはその文言）。
- **Large button**（大きい字のボタン。見本の `.gb.lg`・`.pb`）: 高さ `layout.editorLargeButton` 30・padding 0 `layout.editorLargeButtonPadX` 14・radius `layout.editorLargeButtonRadius` 8。地は 4 種類——accent（地 `accent.primary`・字 `type.editorEmptyButton` `on.accent`）・中立（地 `surfaceInk` `opacity.editorTextButtonFill` .08・字 `type.editorEmptyText` `text.primary`）・danger（地 `danger`・字 `type.editorEmptyButton` `editor.onDanger`）・色の指定（地はその色・字 `type.editorEmptyButton` `on.accent`）。字の後ろに Key cap（任意。間 `layout.editorTextButtonKeyGap` 11）。色の付いた地では、Key cap の地を黒 `opacity.editorLargeButtonKeyCap` .16・印を字と同じ色にする。押せない姿は全体を `Opacity.disabled` に薄める。押してもフォーカスを取らない。ツールチップと VoiceOver の名前は字（別の文言を渡したときはその文言）。本体の空のときの表示のボタンはこの部品。
- **Editor bar**（エディター面の上端・全幅 `layout.editorBar` 36。下端の 1px `borderInk` .07〔light ×1.4〕を含む。→ [editor/shell](../spec/editor/shell.md)）: 地は面の veil（バーの分とバーより下の分を別に塗る）。左 padding 8・右 12・gap 6 で、左から次を並べる。**左の列の開閉**は 26 角・radius 7・印 14（`M2.5 3.5h11v9h-11zM6 3.5v9`・stroke 1.4）で、開いている間は押された姿（地 `surfaceInk` .08・印 `text.primary`）、閉じている間は地なし・印 `text.secondary`。**画面の切り替え**は溝（padding 2・項目の間 2・radius 9・地 `editor.barGroove` に `editor.barInset` の内側の影〔ぼかし 1・下 1〕・枠 1px `surfaceInk` .05）に `Changes`・`PR`・`Files` の 3 項目（高さ 24・padding 0 11・radius 7・字と添え字の間 6）。字は `type.editorBarSwitch`、添え字（件数・`#番号`）は `type.editorBarCount`。選んでいる項目は地 `surfaceInk` .11 に上縁の明かり（`surfaceInk` .10 の内側の影・下 1）と下の影（`editor.barInset`・ぼかし 1・下 1）を付けて浮かせ、字 `text.primary`・添え字 `accent.bright`。選んでいない項目は地なし・字 `text.secondary`・添え字 `editor.muted`。件数は 1000 以上で「999+」。PR の画面を出していて失敗したチェックが在る間は、PR の項目の添え字の後ろ（間 6）に丸 `editorBarFailureDot` 6 `danger`。**⌥ 案内（「⌥ 端末を表示」／「⌥ ハーネスを表示」）**は直下のタブ形態に応じて出し分け、右寄せ・gap 7 で、⌥ の Key cap（印）と字 `type.editorBarHint` `editor.muted`。押せない。透かしている間は、札を地 `accent.primary`・印 `on.accent`、字を `text.primary` にする（押している間の姿）。**今の項目のボタン**は画面の切り替えの右に、区切り線（1×`layout.editorBarSeparator` 16・`borderInk` `opacity.editorBarSeparator` .15〔light ×1.4〕・左右 6）の後に置く。高さ `layout.editorItemButton` 26・padding 0 `layout.editorItemButtonPadX` 8・radius `layout.editorItemButtonRadius` 7・中の間 `layout.editorItemButtonGap` 6・地 `surfaceInk` `opacity.editorItemButtonFill` .06・枠 1px `surfaceInk` `opacity.editorItemButtonBorder` .05、一覧を開いている間は地 `opacity.editorItemButtonOpen` .11。末尾に ▾（`M4 6.5L8 10l4-3.5`・`layout.editorItemButtonCaret` 14・`editor.muted`）。Files の中身はファイルのアイコン `layout.editorFileIcon` 13・親のパス `type.editorItemButtonPath` `editor.muted`・名前 `type.editorItemButtonName` `text.primary`（仮の文書は斜体）・印の丸（`layout.editorItemDot` 7。未保存は `text.primary`、ディスクが変わったは `editor.caution`）。Changes・PR の中身は状態の字（`type.editorDiffHeaderBadge`・幅 `layout.editorDiffHeaderBadge` 12・色はエクスプローラーの git の字と同じ）と名前 `type.editorItemButtonName` `text.primary`。仮の文書のときは、ボタンの右に **Tag**「プレビュー」と、Text button の地つきの変種「開いたままにする」（検索結果の列に焦点がある間だけ、後ろに ↵ の Key cap）を置く。画面ごとの部品は、今の項目の後ろ（中ほど・左寄せ）と ⌥ 案内の後ろ（右端・右寄せ）に並べる。左寄せと右寄せの間は、幅 0 の伸びる隙間（隣とは gap 6 で離れる）。共通の部品は次のとおり。**中ほどの札**は高さ `layout.editorBarChip` 26・radius `layout.editorBarChipRadius` 7・padding 0 `layout.editorBarChipPadX` 8・中の間 `layout.editorBarChipGap` 6・字 `type.editorBarChip` `text.primary`・地なし。地つきの変種（同期）は地 `surfaceInk` `opacity.editorBarChipFill` .08・padding 0 `layout.editorBarChipFilledPadX` 9・中の間 `layout.editorBarChipFilledGap` 7・字 `type.editorBarChipFilled`。押せない姿は全体を `Opacity.disabled` に薄める。押す働きを持たない表示だけの札もあり、ボタンとしては読まれず、押下も受けない。**アイコンのボタン**は `layout.editorBarIconButton` 26 角・radius `layout.editorBarIconButtonRadius` 7・印 `layout.editorBarIconGlyph` 14・印 `text.secondary`。押された姿は地 `surfaceInk` `opacity.editorBarIconPressed` .08・印 `text.primary`（左の列の開閉はこの部品）。**右端の主な操作のボタン**は左に `layout.editorBarActionLead` 12 の空き、高さ `layout.editorBarAction` 26・radius `layout.editorBarActionRadius` 7・中の間 `layout.editorBarActionGap` 7・padding 0 `layout.editorBarActionPadTrailing` 6 0 `layout.editorBarActionPadLeading` 11・地 `accent.primary` `opacity.editorBarActionFill` .24・枠 1px `accent.primary` `opacity.editorBarActionBorder` .6・名前 `type.editorBarAction` `text.primary`・末尾の ▾ は `accent.bright`。開いている間は地 `opacity.editorBarActionOpen` .36、押せない姿は全体を `Opacity.disabled` に薄める。VoiceOver の名前は、ツールチップと別の文言を渡せる。名前の後ろに、いつも出す添え（レビューの未送信の数）と、幅が足りなければ出さない添え書き（コミットの「ステージ済み +125 −3」）を置ける。区切り線は、その後ろに続く部品の一部として、その部品の中に置く（部品が落ちれば一緒に落ちる）。Files の中ほどには、⌘F で出す**ファイル内検索の欄**を区切り線の後に置く: Field frame の高さ `layout.editorBarFind` 26、本来の幅 `layout.editorBarFindWidth` 290（狭ければ `layout.editorBarFindMinWidth` 180 まで縮む）。入力 `type.editorBarFind` `text.primary`・プレースホルダ「ファイル内を検索」`editor.muted`（変換中は出さない）。右の添え物は件数 `type.editorBarFindCount` `editor.muted`（一致なしは `danger`）・右に `layout.editorBarFindCountTrailing` 6。フォーカスが無い間は枠を付けない。

幅が足りなければ、部品は決まった順に譲る（まるごと出さないか、狭い姿に替わる）——先に譲るものから ⌥ 案内（「⌥ 端末を表示」／「⌥ ハーネスを表示」）・ファイル内検索の欄の幅・右端のボタンの添え書き・中ほどの札の広い姿・今の項目のボタンの広い姿（親のパス、その次に名前の全体）・中ほどの札まるごと。ある部品が収まらなくても、ほかの部品は幅が余れば出る。そのため、中ほどの札まるごとが落ちると、空いた幅で、先に譲っていた部品が広い姿に戻ることがある。落とした部品は描かれず、押下も受けない。今の項目の名前は、幅が在る間は中ほどを省き（先頭と末尾が残る）、中ほどの札の名前（ブランチ名）は末尾を省き（先頭が残る）、どちらもそれより狭ければ先頭の字と「…」にする。今の項目のボタンの名前は、先頭の 1 字と「…」より狭くならない——中ほどの札が出ているのに、今の項目の名前が 1 字も読めない姿を作らないため（中ほどの札の名前〔ブランチ名〕は、先頭 `layout.editorBarChipReadablePrefix` 4 字と「…」より狭くならない）。開閉・切り替え・今の項目のボタン・Tag・「開いたままにする」・ファイル内検索の欄・右端の主な操作のボタンは落とさない。落とせない部品だけで幅を越えれば、右端が切れる。
- **Tag**（状態を示す札。見本の `.tg`）: 字 `type.editorTag` `text.secondary`・padding `layout.editorTagPadY` 1 `layout.editorTagPadX` 6・radius `layout.editorTagRadius` 4・枠 1px `surfaceInk` `opacity.editorTag` .2。上のバーの「プレビュー」と一覧の行の「現在」「プレビュー」。AppKit の描画も同じトークンを読む。
- **Item list**（今の項目のボタンに付いて浮く一覧。見本の `.ofl`。→ [editor/shell](../spec/editor/shell.md) の開いているファイルの一覧）: ボタンの左下（上端は上のバーの下端）に、幅 `layout.editorItemListWidth` 420（面が狭ければ面の幅）。地・枠・影は popup の段のガラス（`Glass.surface(.popup)`・`Glass.border(.popup)`・elevation popup・radius 10）。内側の padding `layout.editorItemListPad` 5。行は高さ `layout.editorItemListRow` 26・padding 0 `layout.editorItemListRowPadX` 8・間 `layout.editorItemListRowGap` 8 で、選択の地 `editor.listSelection`・ホバーの地 `surfaceInk` `opacity.editorItemListHover` .045〔light ×0.6〕、どちらも radius `layout.editorItemListRowRadius` 6。**見出しの行**は題 `type.editorItemListHeading` `editor.muted`・間 6・数 `type.editorItemListCount` `editor.muted`・右端に Key cap（字。開いているファイルの一覧だけ）。**ファイルの行**はファイルのアイコン 13・名前 `type.editorItemListName` `text.primary`（仮の文書は斜体）・ディレクトリ `type.editorItemListDirectory` `editor.muted`（頭から省く）・Tag・右に印の枠 `layout.editorItemListMark` 16（× は `layout.editorItemListMarkGlyph` 10・`editor.muted`、枠のホバーで地 `opacity.editorItemListMarkHover` .10・radius 4・× は `editor.text`。丸は Editor bar と同じ色）と状態の字の列 `layout.editorItemListBadge` 12（`type.editorItemListBadge`・色はエクスプローラーの git の字と同じ）。変更ファイルの一覧の行は印を出さず（枠の幅は空けたまま）、PR の確認済みのファイルは名前を `editor.muted` にする。**操作の行**は padding 0 `layout.editorItemListActionPadX` 10・字 `type.editorItemListAction` `text.primary`・右端に Key cap（任意。見出しの行の Key cap と同じ描き方で、題は Key cap の手前で省く）。選べない操作の行は、字と Key cap を `Opacity.disabled` に薄め、ホバーの地を付けない。**親の行**（Changes と PR の変更ファイルの一覧）はアイコン `layout.editorFileIcon` 13 `editor.muted`（Changes は一覧を表すアイコン、PR は概要のアイコン）・題 `type.editorItemListName` `text.primary`・（Changes だけ）数 `type.editorItemListCount` `editor.muted`（余白と間はファイルの行と同じ padding 0 `layout.editorItemListRowPadX` 8・間 `layout.editorItemListRowGap` 8。幅が足りなければ数の手前で題を省略する）。**下の案内**は高さ `layout.editorItemListFooter` 34（上の空き 5・線 1px `borderInk` .07・上下 padding 7 3）に Key cap と字 `type.editorItemListHint` `editor.muted`（札と字の間 5・案内の間 `layout.editorItemListHintGap` 14）。高さは行の数に合わせ、面の下端から `layout.editorItemListBottom` 12 を残して頭打ちにする。
- **Editor dock**（上のバーの右下の置き場。見本の `.cpd`・`.rvd`）: バーの下端から `layout.editorDockTop` 6・面の右端から `layout.editorDockTrailing` 12 の所に、上からポップアップと札を右寄せ・間 `layout.editorDockGap` 6 で縦に並べる。置き場の幅は `layout.editorDockWidth` 620（面が狭ければ面の幅 − 24）、高さは面の下端から `layout.editorDockBottom` 12 を残すまで。札は、本体の上端に帯（行選択バナー `layout.editorDiffSelectionBanner` 32・差分の見出し `layout.editorDiffHeader` 36、両方出ていれば合算）が留まっていれば、その下端から 6 の所より上には置かない（帯の文とボタンを覆わない。PR の概要の一覧で先頭の概要の区画が上端に見えている間は帯なしと同じくバーの下端から 6。ポップアップはバーの下端から 6 のまま、開いている間は札がその下に並ぶ）。札は自分の高さを取り、ポップアップは残りの高さを上限に縮む。バーより下の層に置くので、⌥ の透かしで一緒に見えなくなる。**ポップアップの地**は幅 `layout.editorPopupWidth` 520（置き場が狭ければ置き場の幅）、popup の段のガラス・radius `layout.editorPopupRadius` 14。色を渡すと、縁 1px（色 `opacity.editorPopupTintBorder` .5）・上端から `layout.editorPopupTintHeight` 132 までの縦のグラデーション（色 `opacity.editorPopupTintTop` .17 → 0）・外の光（色 `opacity.editorPopupTintGlow` .13・radius `layout.editorPopupGlow` 22）が付く。**札の地**は popup の段のガラス・radius `layout.editorCardRadius` 10・最小の高さ `layout.editorCardMinHeight` 34。**失敗の札**は札の地に縁 1px `danger` `opacity.editorFailureBorder` .5、文は `type.editorDockCard` `danger`（行高 1.55・padding `layout.editorCardPadY` 8 `layout.editorCardPadX` 14・幅の上限 620 で折り返し、字を選択できる）、右上に ×（枠 `layout.editorCardClose` 20・印 `layout.editorCardCloseGlyph` 10・`editor.muted`、周りの空き `layout.editorCardClosePad` 7。ホバーで地 `surfaceInk` `opacity.editorCardCloseHover` .10・radius `layout.editorCardCloseRadius` 4・印 `editor.text`）。**実行中の札**（Changes。見本の `.dks.run`）は札の地に、padding 0 `layout.editorRunningPadTrailing` 6 0 `layout.editorRunningPadLeading` 14・間 `layout.editorRunningGap` 10 で、操作名 `type.editorDockCard` `text.primary`、進捗の行 `type.editorRunningProgress` `editor.muted`（列の幅 `layout.editorRunningProgressWidth` 420・末尾省略。リモートと話す段だけ）、Text button の地つきの変種「止める」。上端に Search panel と同じ流れる線（高さ `layout.editorProgressLine` 2・角丸に掛からないよう左右を `layout.editorCardRadius` 10 だけ空ける）。幅は、進捗の行が無ければ中身なり、在れば行の字数に依らず進捗の列を 420 に取った幅（届くたびに字数が変わる行で、右寄せの札の左端が揺れない）。置き場が狭ければ進捗の列から縮む。札はフォーカスを取らず、出入りに動きを付けない。置き場が押下を受けるのは、見えている物（ポップアップの地・札の地・中身が地の外に並べた物）の枠の中だけで、何も無い所の押下は下の本体へ届く。
- **Changes bar parts**（Changes の画面の上のバーの部品。git 管理下と分かっている間だけ。→ [editor/source-control](../spec/editor/source-control.md)）: **ブランチ名の札**は表示だけの中ほどの札（素の姿。前に区切り線）に、ブランチの印 `layout.editorBranchGlyph` 12 `text.primary` と名前（末尾を省略し、先頭の `layout.editorBarChipReadablePrefix` 4 字と「…」より縮めない）。**同期のボタン**は中ほどの札の地つきの変種に「同期」と、先行・遅れの数（上向き・下向きの矢印 12 `text.secondary` と数 `type.editorSyncCount` `text.secondary`、矢印と数の間 `layout.editorSyncArrowGap` 1、↑ と ↓ の組の間 7。0 の側は出さない）、または「ブランチを公開」。ネット操作の間と、upstream がリモートに無い間（「同期」の字だけ）は押せない姿（disabled）。**「コミット」**は右端の主な操作のボタンで、譲る添え書きに「ステージ済み」（`type.editorItemListHint` `text.secondary`）と、間 6 で追加の数 `diff.added`・削除の数 `diff.removed`（どちらも `type.editorBarCount`。＋・− の記号でも区別する。0 の側は出さない）。押せない姿は使わない。
- **Commit popup**（Changes のコミットのポップアップ。見本の `.cpo`。置き場とポップアップの地は Editor dock）: 地は色なし。行（padding `layout.editorCommitRowPad` 8 8 8 `layout.editorCommitRowPadLeading` 14・間 `layout.editorCommitRowGap` 9・上揃え）に、記号「❯」（`type.editorCommitPrompt` `accent.bright`・高さ 30）、メッセージ欄（`type.editorCommitMessage` `text.primary`・行の高さ `layout.editorCommitMessageLine` 20・1 行のときの高さ `layout.editorCommitMessage` 30・左右の余白なし・地と枠なし・空のときの文「メッセージ」`editor.tertiary`。10 行まで伸び、その先は中でスクロール）、分割ボタン（高さ `layout.editorLargeButton` 30・radius `layout.editorLargeButtonRadius` 8・地 `accent.primary`。左「コミット」`type.editorEmptyButton` `on.accent` ＋ Key cap ↵〔地 黒 `opacity.editorLargeButtonKeyCap` .16・字 `on.accent`・字との間 `layout.editorTextButtonKeyGap` 11〕、padding 0 `layout.editorCommitButtonPadTrailing` 10 0 `layout.editorCommitButtonPadLeading` 12。区切り 1px 黒 `opacity.editorCommitDivider` .22。右 ▾ 14 `on.accent`・padding 0 `layout.editorCommitCaretPadX` 7）。「コミット」が押せない姿は、ボタン全体の地を `surfaceInk` `opacity.editorCommitNeutral` .09・区切りを `surfaceInk` `opacity.editorCommitNeutralDivider` .12・▾ を `text.primary` にし、左の字と Key cap を `Opacity.disabled`。**赤い行**（コミットの操作の失敗）: 上に 1px `danger` `opacity.editorCommitFailureLine` .3、地 `danger` `opacity.editorCommitFailureGround` .1（下の角だけ radius 14）、padding `layout.editorCommitFailurePadTop` 9 `layout.editorCommitFailurePadX` 14 `layout.editorCommitFailurePadBottom` 10・間 `layout.editorCommitFailureGap` 8 で、警告の印 14 `danger`（上 `layout.editorCommitFailureGlyphTop` 2）と文 `type.editorDockCard` `danger`（行高 1.55・字を選択できる）。**▾ のメニュー**は地のすぐ下（間 `layout.editorCommitMenuGap` 6）に右寄せ・幅 `layout.editorCommitMenuWidth` 250、popup の段のガラス・radius `layout.editorCommitMenuRadius` 10・padding `layout.editorItemListPad` 5 に、Item list の操作の行（高さ 26・ホバーと選択の地も Item list と同じ。見本の行 28・紫のホバーとは違う）。押せない項目は行の字と Key cap を `Opacity.disabled`。「コミットしてプッシュ」の右に Key cap「⌘↵」（見出しの行の Key cap と同じ描き方・右の余白は操作の行と同じ 10）。下の案内は出さない。
- **Editor confirm**（面の中の確認。破棄の確認。見本の `.veil`・`.sht`）: 面の全体（上のバーを含む）に幕 `editor.confirmVeil`。ダイアログは幅 `layout.editorConfirmWidth` 430（面が狭ければ左右に `layout.editorConfirmInset` 12 を残す）・左右の中央・面の上端から `layout.editorConfirmTop` 150、popup の段のガラス・radius `layout.editorConfirmRadius` 14、padding `layout.editorConfirmPadTop` 18 `layout.editorConfirmPadX` 18 `layout.editorConfirmPadBottom` 14。題 `type.editorConfirmTitle` `text.primary`（行高 1.45）、本文 `type.editorConfirmMessage` `text.secondary`（行高 1.6・上 `layout.editorConfirmMessageGap` 6）、ボタン列（上 `layout.editorConfirmButtonsGap` 16・右寄せ・間 `layout.editorConfirmButtonGap` 8）に Large button の中立「キャンセル」＋ Key cap「esc」と、danger の確定。行高の余りは、行の間と 1 行目の上・最後の行の下に半分ずつ置く。見本は幕を上のバーだけに掛けるが、後ろを押せるように見えるので面の全体に掛ける。⌥ の透かしの間は幕ごと見えなくなる。VoiceOver ではダイアログの名前（破棄なら「変更を破棄」）を読み、モーダルとして扱う——出ている間は、幕の裏（上のバー・本体・左の列）を VoiceOver から隠す。
- **Explorer**（Files の画面の左の列。標準 264 ＋右の 1px・ドラッグで可変）: 地 `editor.sidebarGround`・右 1px `borderInk` .07。ぼかしは持たない（面内の in-flow 面は窓のブラーに委ねる。§1-6）。題の行を持たず、上端は上の行（padding `layout.editorTreeTopPad` 8・高さ `layout.editorTreeField` 26）: 左に絞り込みの欄（Field frame の高さ 26・入力 `type.editorTreeFilter` `text.primary`・プレースホルダ「ファイルを絞り込む」`editor.muted`。右のツールとの間 `layout.editorTreeFieldGap` 4）、右に 22 角のアイコンボタン 3 つ（間 2・radius 4・hover 地 `surfaceInk` .08 ＋ 文字 `editor.text`、既定の文字 `editor.muted`）。結果を 0.3 秒より長く待つ間は、上の行の下端に Search panel と同じ流れる線。上の行の下に、絞り込みの文（`type.editorSearchNote` `editor.tertiary`・padding 0 12 8）。一覧は左右の内側 `layout.editorTreeInset` 6。ツリー行 `layout.editorRow` 20・padding 0 `layout.editorTreeRowTrailing` 8 0 `layout.editorTreeRowLeading` 4。行は左から決まった順に並ぶ枠の列で、PR panel の変更ファイルの列も同じ枠の列を使う: 字下げ（深さ d ぶん、1 段 `layout.editorTreeIndent` 12）→ シェブロンの枠 `layout.editorTreeTwistie` 16（中央にシェブロン `layout.editorTreeChevron` 12 `editor.muted`。ファイルの行は空き）と右 `layout.editorTreeTwistieGap` 2 →〔PR だけ〕確認済みのチェック → アイコン `layout.editorFileIcon` 13 と右 `layout.editorTreeIconGap` 5 → 名前 → 伸びる空き → 右端の印。フォルダとファイルが同じ列を持つので、同じ階層のアイコンの左端と名前の左端がそろう（左列の左端から、Files ではアイコン 28 + 12d・名前 46 + 12d）。字下げの線は各段の左から（16 − 1）÷ 2 = 7.5 に 1px（`borderInk` `opacity.editorTreeGuide` .08。選択の行とその祖先のフォルダの行は `accent.primary`）で、親のフォルダのシェブロンの中央の真下を通る。ディレクトリはフォルダのアイコン（開閉で替わる）と名前（`type.editorTreeRow` の前の段 `text.secondary` と、`type.editorTreeFolder` の最後の段 `text.primary`。頭から省略）、ファイルはファイルのアイコンと名前（`type.editorTreeRow`。`text.secondary`、開いている行と選択の行は `text.primary`。git の状態で塗らない）。開いている文書の行は、名前の右に印の枠（16 角。中央の丸の右端から git の字の列まで `layout.editorTreeDotGap` 8 になるよう、枠の右は 8 −（16 − 7）÷ 2 = 3.5）: × は 10（`m4 4 8 8M12 4l-8 8`・stroke 1.4）`editor.muted`（hover で枠に地 `surfaceInk` .10〔light ×0.6〕・× `text.primary`）、丸は `layout.editorItemDot` 7（未保存 `text.primary`・ディスクが変わった `editor.caution`。枠の hover で × に替わる）。右端に git の字（`type.editorTreeBadge`・幅 `layout.editorTreeBadge` 12・中央。M `diff.modified` / A・U `diff.added` / D `diff.removed` / C `danger`）。ディレクトリ行は字を持たない。行の地は行の高さいっぱいの radius `layout.editorTreeRowRadius` 6: 選択 `editor.listSelection`、開いている行は `surfaceInk` `opacity.editorTreeOpen` .06 と 1px の枠 `surfaceInk` `opacity.editorTreeOpenBorder` .05、hover は `surfaceInk` `opacity.editorTreeHover` .045（light ×0.6）。ツリーが溢れたときのつまみ: 右端・幅 `layout.editorSidebarScrollbar` 10・角なしの矩形・`editor.scrollbarSlider`（つまみの上 `Hover`・ドラッグ中 `Active`）・最小の長さ 20・トラックの地と枠なし。一覧の上にポインタがある間・スクロール中・ドラッグ中だけ見え、出方は本体のスクロールバーと同じ（`editorSliderFadeIn` / `editorScrollbarHideDelay` / `editorScrollbarFadeOut`）。ツリーの末尾（最後の行の下）に行 1 つ分（`layout.editorRow` 20）の空き。
- **Search panel**（Files の画面の左の列のもう 1 つのパネル。器は Explorer と同じ部品、見出しは検索パネルのもの）: 見出し `layout.editorSearchHeader` 38（padding 0 `layout.editorSearchHeaderTrailing` 8 0 `layout.editorSearchHeaderLeading` 12・部品の間 `layout.editorSearchHeaderGap` 6）。左から、題 `type.editorSearchTitle` `text.primary`・伸びる余白・すべて折りたたむ／すべて展開（Explorer の上の行のツールと同じ 22 角のアイコンのボタン）・Text button「ツリーに戻る」＋ Key cap「esc」。2 秒を超えた検索の間は、Text button の字が「止める」に替わる。見出しは Text button の幅を 2 つの字の長い方に合わせて確保して Text button を右へ寄せ、字が替わっても Key cap と、すべて折りたたむ／すべて展開のボタンの位置を動かさない（「止める」の間は、そのボタンと字の間が広く空く）。幅が足りなければ Key cap を出さず、それでも足りなければ見出しの中身が右端から切れる。検索中は見出しの下端に `accent.primary` の細い帯が左から右へ流れる。入力欄は Field frame の高さ 28（外側 padding 0 8 `layout.editorSearchFieldBottom` 6・入力 `type.editorSearchField` `text.primary`・プレースホルダ `editor.tertiary`〔変換中は出さない〕）。右の添え物はオプション 3 つ（間 6）。オプション 20 角 radius 3・`type.editorSearchOption`・`editor.muted`（ab は下線）、hover 地 `surfaceInk` .08、有効は地 `accent.primary` .25・枠 `accent.primary` .55・文字 `accent.bright`。エラーの文は入力欄の下に `danger`。件数の文はその下・結果の列の上（padding `layout.editorSearchSummaryTop` 4 12 8・`type.editorSearchNote`・`editor.tertiary`）。まとまりの見出し 20（padding 0 12・gap 6: シェブロン 10 `editor.muted`〔畳むと右向き〕・ファイルのアイコン 13・名前 `type.editorSearchFile` `text.primary`・ディレクトリ `type.editorSearchDirectory` `editor.tertiary`〔長ければ頭を省略〕・右端の件数バッジ 最小 18×16 capsule・地 `surfaceInk` .10・`type.editorSearchCount` `text.secondary`）。一致の行 20（左 40・右 12・`type.editorSearchMatch`: 前 `editor.tertiary`・一致は地 `editor.caution` .30 radius 2 ＋ `text.primary`・後ろ `editor.muted`。狭ければ後ろ → 前の頭 → 一致の順に省略し、前と後ろには省略記号 1 つぶんを残す）。選択は `editor.listSelection`。結果の列は、見えている行だけを持って使い回す自前の列（AppKit）で描く——行は最大 2 万になり、行の数が変わっても手間が行の総数に依らないようにするため（行の少ないエクスプローラーのツリーは SwiftUI のまま）。行の高さは見出しも一致も 1 つ（VS Code の検索の結果と同じ）。結果のどちらの列も、つまみと末尾の 1 行分の空きは Explorer と同じ。
- **Source control panel**（Changes の画面の左の列のパネル。見本の `.tree` の Changes の姿。器は Explorer と同じ部品で、ヘッダーを持たない。→ [editor/source-control](../spec/editor/source-control.md)）: 上から**タブの行**（PR panel の切り替えと同じ部品——padding `editorSidebarTabsTop` 8・`editorSidebarTabsPadX` 8・`editorSidebarTabsBottom` 6・間 `editorSidebarTabGap` 2。「変更」に件数を添える。右端にツール 20 角 radius 4・間 `editorScmToolGap` 1〔再読込と、プル / プッシュ / フェッチの OS のメニューを出す「…」〕・印 13・`editor.muted`、hover 地 `surfaceInk` .08 ＋ `editor.text`）、変更のタブなら**絞り込みの欄**（Field frame の欄 高さ `editorPrFilterField` 26・padding 0 8 8・空のときの文「ファイルを絞り込む」）と**変更の列**、グラフのタブなら**グラフの列**（上の余白 `editorScmGraphTop` 4、左の列の残りの高さを全部取る）。変更の列は行の左右 `editorScmListInset` 6 の内側に帯を置き、行の地（hover `surfaceInk` .045・選択 `editor.listSelection`）は角丸 6。**「すべての変更」の行**は列の先頭に常に 1 行置き、高さ `editorRow` 20 + 下の間隔 `editorScmAllGap` 3（地は上の 20、padding 0 8・gap 6）: 一覧アイコン `editorScmAllGlyph` 14・名前 `type.editorScmFile`（選んでいれば `text.primary`、ほかは `text.secondary`）・右端に総件数のバッジ（区分の見出しの「変更」と同じ丸い札）。**区分の見出し** `editorScmSectionHead` 22（下に `editorScmSectionGap` 1、「変更」の見出しの上に `editorScmSectionSpace` 7。padding 0 4 0 8）: 名前 `type.editorScmSection`（ステージ済みは `text.primary`、変更は `text.secondary`〔ポインタが乗る・選ぶと `text.primary`〕）・間 6・件数のバッジ（capsule、最小幅 17・高さ 15・左右 5・`type.editorScmCount`。ステージ済みは地 `accent.primary` .22・字 `accent.bright`、変更は地 `surfaceInk` .08・字 `text.secondary`）・右端に一括操作のボタン（21×20・radius 4・印 15・間 2。素は `editor.muted`、hover 地 `surfaceInk` .11 ＋ `text.primary`、押せない姿は `editor.muted` .35）。**ファイルの行** `editorRow` 20（padding 0 8・gap 6）: ファイルのアイコン 13・名前 `type.editorScmFile` `text.secondary`（選ぶと `text.primary`。省かない）・ディレクトリ `type.editorScmPath` `editor.tertiary`（末尾を省く）・操作のボタン 20 角（radius 4・印 14・間 2。hover 地 `surfaceInk` .12。破棄はポインタが乗った行か選んでいる行にだけ描き、場所はいつも取る）・間 4・状態の字 `type.editorScmBadge`（幅 12・中央。M `diff.modified`・A と U `diff.added`・D `diff.removed`・C `danger`）。**注記の行** `editorScmNote` 25（左 14・上 5・`type.editorScmNote` `editor.muted`）。ブランチの行 22（枠・地・hover を持たない。padding 0 12 0 20・gap 6: ブランチの印 9 `accent.bright` は点の列 16 の中央、名前と先行/遅れ `type.editorScmBranch` はコミットの題の左端から〔名前 `editor.text`・数 `editor.tertiary`。狭ければ名前を優先し、数を末尾から省く〕）。コミットの行 22（padding 0 12 0 20・gap 6: 点の列 16〔未 push は 7 の塗り `accent.bright` と 2 の輪 `bg.base`、push 済みは 7 の中抜き 1.5 `editor.tertiary`〕・縦の線 1px `borderInk` .12〔左 27、先頭と末尾の行は端を 8 空ける〕・題 `type.editorScmCommit`〔未 push `editor.text`・push 済み `editor.muted`。札との間は、伸びる余白の両側の gap 6 ずつで 12、札が無ければ右端の padding との間 6〕・右端に ref の札 15〔radius 3・padding 0 5・枠 1px・ブランチの印 8 と間 3・`type.editorScmRef`、local は字 `accent.bright`・地 `accent.primary` .18・枠 `accent.primary` .4、remote は字 `editor.muted`・地 `surfaceInk` .06・枠 `borderInk` .14。札どうしの間 4〕）。コミットの行は hover の地を持たない（押せない）。「さらに表示」22（左 42・`type.editorScmMore` `editor.muted`、hover で `editor.text`）。変更の列とグラフの列は Search panel と同じ自前の列（AppKit）。行のボタン（＋・−・未追跡の破棄）を押した後、ポインタが列の上に居る間は次の行をポインタの下に留める。上へは列の先頭が見えるまでしか送らず（列の上に空きを作らない）、下は送りきれなければ一時の空きを足す（ポインタが出る・ホイール・つまみ・キーで動かすと消える）。ポインタが押したボタンの枠の中に居る間、その枠の中の押下は留めている行の同じボタンにだけ届く（列の外のものにも届かない）。どちらの列も、つまみと末尾の 1 行分の空きは Explorer と同じ。git 管理外のときの一言は Empty state の左の列の一言。**区分の一覧の先頭の帯**（本体の差分の並びの先頭の絵の区画。見本の `.prop-stream-group-head`）: 高さ `editorScmBand` 30（下端の罫線 `editorDiffFoldLine` を含む）・地 `editorDiffFoldGround`・左 `editorScmBandLeading` 14・右 `editorScmBandTrailing` 12・部品の間 `editorScmBandGap` 8: 名前 `type.editorScmBand`（ステージ済みは `accent.bright`、変更は `text.primary`）・ファイル数 `type.editorScmBandCount` `editor.tertiary`・右寄せの Text button（変更の総件数が 1 以上なら先頭に「すべて表示」〔空区分でも出す〕、続けて一括操作のボタン〔印 `editorScmBandGlyph` 12。「ステージ」は地の付いた変種。入るファイルが無い一括操作は Text button の押せない姿〕）。区分が空なら、帯の下に一文（差分を表示できない理由の一文と同じ字と余白・`editor.muted`）と下端の罫線。
- **PR panel**（PR の画面の左の列のパネル。見本の `.tree` の PR の姿。器は Explorer と同じ部品で、ヘッダーを持たない。→ [editor/pull-request-panel](../spec/editor/pull-request-panel.md)）: 上から**切り替え**（左の列のタブ。padding `editorSidebarTabsTop` 8・`editorSidebarTabsPadX` 8・`editorSidebarTabsBottom` 6・間 `editorSidebarTabGap` 2。ボタンは高さ `editorSidebarTab` 24・左右 `editorSidebarTabPadX` 9・radius `editorSidebarTabRadius` 6・gap 6、題 `type.editorSidebarTab`・数 `type.editorSidebarTabCount`。出している側は地 `editor.listSelection`・字 `text.primary`、ほかは字 `editor.muted`。Source control panel のタブの行と同じ部品）、**絞り込みの行**（padding 0 8 8・間 2: Field frame の欄 高さ `editorPrFilterField` 26・右 4、押している間だけ効くボタン 3 つ `editorPrFilterButton` 24 角・radius `editorPrFilterButtonRadius` 6・印 14。素は `editor.muted`、押している間とホバーは地 `surfaceInk` .08・`text.primary`）、**進み具合**（padding 0 12 10・gap 10: 「M/N 確認済み」`type.editorPrProgress` `text.secondary` と棒 高さ `editorPrProgressBar` 3・角丸・地 `surfaceInk` .1・確認済みの割合を `accent.primary`）、一致が無ければ「一致するファイルがありません。」（Explorer の文の行と同じ字）、**変更ファイルの列**（AppKit の自前の列）。列の行は Explorer のツリー行と同じ寸法と字で、左右 `editorTreeInset` 6 の内側に地の枠（radius `editorTreeRowRadius` 6）を持ち、選択は `editor.listSelection`、hover は `surfaceInk` .045。「概要」の行は高さ `editorRow` 20 + `editorPrOverviewRowGap` 3（地は上の 20）で、地の左から 8 に印 `overview` 14、その右 6 に名前 `type.editorTreeRow`（`text.secondary`、選択中は `text.primary`）。フォルダ・ファイルの行は高さ `editorRow` 20 で、Explorer の枠の列（字下げの線・シェブロンの枠・アイコン・名前）の、シェブロンの枠とアイコンの間に確認済みのチェック `editorPrCheckbox` 14（radius `editorPrCheckboxRadius` 4、左 4 右 6。付いた姿と一部は地 `accent.primary` にレ点か横線 7×2 `accent.checkStroke`、空は地 `editorPrCheckGround` と 1px `surfaceInk` .28 の枠）を挟む（左列の左端から、チェック 32 + 12d・アイコン 52 + 12d・名前 70 + 12d）。リスト表示の行は深さ 0 のファイルの行。名前はフォルダが前の段 `type.editorTreeRow` `text.secondary`・最後の段 `type.editorTreeFolder` `text.primary`、ファイルは `type.editorTreeRow` `text.secondary`（確認済みは `editor.muted`、選択中は `text.primary`）。リスト表示ならディレクトリは `type.editorScmDirectory` `editor.muted`（名前の右 8）・右 8 に状態の字 `type.editorTreeBadge`（幅 `editorTreeBadge` 12・中央。追加 A `diff.added`・それ以外 M `diff.modified`）と、その左 8 にコメントの数（印 12 と数 `type.editorPrCount`、間 3、`editor.waiting`）。**コミットの列**の行は高さ `editorPrCommitRow` 44・左右の内側 `editorPrCommitInset` 6 の左 4: 線と点の列 `editorPrCommitGuide` 14（中央に 1px `borderInk` .15 の線を、行の上端から点の上端までと、点の下端から行の下端までの 2 本に分けて引く。最初のコミットは点の下の 1 本だけ。点 `editorPrCommitDot` 8・上 9・1.5 の輪 `editor.muted`。点の中は塗らず、後ろの地がそのまま見える）・4 右に題 `type.editorPrCommitTitle` `text.secondary`（上 5）とメタの行 `type.editorPrCommitMeta` `editor.muted`。「古いコミット N 件は表示していません」の行は高さ `editorPrCommitNoteRow` 24・`type.editorScmDirectory` `editor.muted`。PR が無い・表示できない・中身の最初の読みが失敗したときは、Empty state の左の列の一言を上端に出す（作成と再読込のボタンは本体の PR overview に出す）。
- **PR overview**（PR の画面の本体の概要の一覧の先頭の絵の区画。見本の `.ov`。面の並びが描く絵。→ [editor/pull-request-overview](../spec/editor/pull-request-overview.md)）: 余白 上 `editorPrOverviewTop` 20・右 `editorPrOverviewTrailing` 24・下 `editorPrOverviewBottom` 16・左 `editorPrOverviewLeading` 22、最大幅 `editorPrOverviewMaxWidth` 940 で左寄せ。**頭の行**（gap `editorPrOverviewMetaGap` 8・`type.editorPrOverviewMeta` `editor.muted`）: 状態の札（高さ `editorPrPill` 20・左右 `editorPrPillPadX` 9・capsule・gap `editorPrPillDotGap` 6 の前に点 `editorPrPillDot` 6・`type.editorPrOverviewPill`。open は字 `success`・地 `success` `opacity.editorPrPillGround` .17、下書きは `editor.muted` で同じ形）・`#番号`・`·`・作者（頭文字の丸 `editorPrAvatar` 16・地 `editor.ghost`・`type.editorPrAvatar` `text.primary`、gap `editorPrOverviewAvatarGap` 6、名前 `text.secondary`）・`コミット N`・追加と削除（`type.editorPrOverviewLines`・gap `editorPrOverviewLinesGap` 6・`+N` `diff.added`・`−N` `diff.removed`）。**題**（上 `editorPrOverviewTitleTop` 8・`type.editorPrOverviewTitle` `text.primary`。選べる文）。**ブランチの行**（上 `editorPrOverviewBranchTop` 10・gap `editorPrOverviewMetaGap` 8・`type.editorPrOverviewMeta` `editor.muted`）: ブランチの札（高さ `editorPrBranchChip` 22・左右 `editorPrBranchChipPadX` 8・radius `editorPrBranchChipRadius` 6・地 `surfaceInk` `opacity.editorPrBranchChip` .07・字 `text.primary`・先頭のブランチは印 `prBranch` `editorPrOverviewGlyph` 12 `editor.muted` と gap `editorPrOverviewChipGlyphGap` 5）→ 印 `arrowRight` 12 `editor.muted` → ベースの札・手元とのずれ（左 `editorPrOverviewDriftLeading` 6・gap 5・印 12。一致はレ点 `checkedOut` と `success`、ほかは `warning` と `editor.caution`）・区切り（Editor bar の区切り線 `editorBarSeparator`）・Text button「説明を表示」と印 `chevronDown`。1 行に入らないときは、ずれを下の行（上 `editorPrOverviewDriftTop` 8・左 0。印は 1 行目に揃え、文は折り返す）へ送る。**説明**（上 `editorPrOverviewDescriptionTop` 12・PR comments の本文と同じ段・字・段の間・インラインコード〔左右の余白と角丸を含む〕・コードブロック・引用・箇条書き。提案の書き方のコードブロックだけはコードブロックとして描く。幅ごとの組版を裏で行い、選べる文で置く）。**区分の見出し**（上 `editorPrSectionTop` 16・最小の高さ `editorPrSection` 24・gap `editorPrSectionGap` 8）: 名前 `type.editorPrSection` `text.primary`・数 `type.editorPrSectionCount` `editor.muted`・右端の字 `type.editorPrSectionNote` `editor.muted`。**状態の表**（見出しの下 `editorPrStatusTop` 8・radius `editorPrStatusRadius` 10・地 `surfaceInk` `opacity.editorPrStatusGround` .045・行の間に 1px `editor.prStatusLine`）: 行は最小の高さ `editorPrStatusRow` 40・gap `editorPrStatusGap` 12・左 `editorPrStatusPadLeading` 14・右 `editorPrStatusPadTrailing` 10・`type.editorPrStatusRow` `text.secondary`。項目名は幅 `editorPrStatusLabel` 64・`type.editorPrStatusLabel` `editor.muted`。値は幅 `editorPrStatusValue` 152・`type.editorPrStatusValue`・印 `editorPrStatusGlyph` 13（stroke 2）と gap `editorPrStatusValueGap` 7（承認・成功はレ点 `checkedOut` と `success`、修正依頼は `changesRequestedStatus` と `editor.waiting`、失敗は × `checksFailed` と `danger`、実行中は 4 分の 3 の円 `checksRunning` と `editor.waiting`、ほかは印なしの `editor.muted`）。詳細は gap `editorPrStatusDetailGap` 8 で、幅に収まらなければ字の末尾を省き、収まらない札や部品は置かない。レビュアーの札は高さ `editorPrReviewerChip` 22・左 3 右 10・capsule・地 `surfaceInk` `opacity.editorPrReviewerChip` .07・gap 6 で、頭文字の丸（頭の行と同じ）・名前 `text.primary`・状態 `type.editorPrReviewerState`（承認 `success`・修正依頼 `editor.waiting`）。チェックの名前は `type.editorPrStatusStrong` `text.primary`、「所要時間 · ワークフローの名前」と区切りの `·` は `editor.muted`。右端に Text button の地つきの変種「ログを表示」と素の姿「すべて表示」。開いたチェックの一覧の行は高さ `editorPrCheckRow` 32・値の列に揃えた左（14 + 64 + 12）・gap 8 で、印 13・名前・弱い字・右端に素の「ログを表示」。**未解決のスレッドの一覧**（見出しの下 `editorPrTodoTop` 8・行の間 `editorPrTodoGap` 4）: 行は最小の高さ `editorPrTodoRow` 48・左右 `editorPrTodoPadX` 10・radius `editorPrTodoRadius` 10・地 `surfaceInk` .045・gap `editorPrTodoRowGap` 8 で、頭文字の丸 `editorPrTodoAvatar` 26（地 `editor.ghost`・`type.editorPrTodoAvatar` `text.primary`）、本文の区画（左 4 右 6）の 1 行目（高さ 18）に書いた人 `type.editorPrTodoAuthor` と間 8 の本文 `type.editorPrTodoText`（どちらも `text.primary`）、2 行目（上 1・高さ 16・`type.editorPrTodoPlace`）に場所 `accent.bright`（押せる場所。ホバーで基線から `editorPrTodoUnderlineOffset` 2 下に下線）と ` · 相対の時刻` `editor.muted`、右に Text button の地つきの変種「表示」。今の diff に置けない行は、本文と場所を `editor.muted` にして場所を押せなくする。PR が無い・表示できないときは、Empty state の本体の見出しと一文とボタン。
- **PR comments**（PR の diff のスレッド。→ [editor/pull-request-comments](../spec/editor/pull-request-comments.md)）: **スレッドの箱**は本文の区画の左端から（右 `editorPrThreadRight` 14・上 `editorPrThreadTop` 6・下 `editorPrThreadBottom` 10 の空き。幅は `editorPrThreadMaxWidth` 680 を上限に、面が狭くても `editorPrThreadMinWidth` 240 を下限にする）、radius `editorPrThreadRadius` 9・地 `editor.prThreadGround`（パネル面の地 .85 の半透明塗り）・枠 1px `editor.prThreadBorder`（accent .35）・影 0 8 22 `editor.prThreadShadow`。見せるよう頼まれて強調している間（`motion.editorPrThreadHighlight` 2s）は、内側の枠 `editorPrThreadHighlightStroke` 1.5 `accent.bright`・外側の輪 `editorPrThreadHighlightRing` 3 `editor.prThreadHighlightRing`（accent .25）・影 0 `editorPrThreadHighlightShadowY` 10 `editorPrThreadHighlightShadowBlur` 26 `editor.prThreadHighlightShadow`（黒 .3）を描く。**頭**は枠の内側に `editorPrThreadHead` 34 と下縁 1px `borderInk` .08（地は箱と同じ）、padding 0 12・gap 8・`type.editorPrThreadHead` 11.5——左に「行 N」`editor.muted`、右から「解決 / 解決を取り消す」（Text button と同じ形の字のボタン）と状態（未送信は点 6＋「未送信」`type.editorPrThreadPending` 11 medium、どちらも `editor.waiting`。解決済みは `editor.muted` で点なし）。頭の、「解決」より左の所は、押すと畳む場所（編集の欄が在る間を除く。ポインタは指の形。地と字は変えない）。畳んだ姿は頭だけ（下縁の線は無い）で、頭の部品は開いた姿と同じ所に置き、「行 N」の後の空いている所に、最初のコメントの書いた人と本文の先頭 1 行（`editor.muted`・末尾省略。1 字も入らなければ出さない）を出す。畳んだスレッドの頭は、「解決」より左の所を押すと開く。**コメントの列**は padding 上 `editorPrThreadListTop` 10・下 `editorPrThreadListBottom` 8・左右 12・件の間 `editorPrThreadCommentGap` 18: 頭文字の丸 `editorPrThreadAvatar` 22（地 `editor.ghost`・`type.editorPrThreadAvatar` 10.5 semibold `text.primary`）と中身の間 10、メタの行（11.5・行高 1.6・gap `editorPrThreadMetaGap` 8: 書いた人 `type.editorPrThreadAuthor` `text.primary`・相対時刻 `editor.tertiary`・未送信の札は Tag の形（`type.editorTag`・字 `editor.waiting`・枠 1px `editor.prPendingBorder`（`editor.waitingInk` .5）））、メタの行の下 `editorPrThreadBodyTop` 3 に本文 `type.editorPrThreadBody` 12.5・行高 1.6・`editor.text`（インラインコード mono 11.5 `accent.bright`・地 `editor.prInlineCode`（accent .12）・radius 4・左右 5／リンク `accent.bright`／コードブロック mono 11.5・地 `sunkInk` .35・radius 4・padding 8／箇条書き字下げ 16・印 `editor.muted`（番号は右揃えで、本文との間 6。最も広い番号の幅に間 6 を足した値が 16 を超える箇条書きは、その値だけ字下げする）／引用は左に線 2 `borderInk` .12 と空き 8・字 `editor.muted`／段の間 6）。**欄のブロック**（返信欄・新しいコメントの欄・編集の欄に共通。見本の `.lab-*`）は、上から入力の段と操作の段、間 `editorPrComposerGap` 8。返信欄と新しいコメントの欄のブロックの余白は 上 `editorPrComposerTop` 6・右 `editorPrComposerRight` 10・下 `editorPrComposerBottom` 10・左 12（頭の無い新しいコメントの欄は上も 10）。入力欄は全幅・radius `editorFieldRadius` 7・地 `surfaceInk` `opacity.editorPrField` .065（フォーカスがある間は `editorPrFieldFocused` .08）・枠 1px `borderInk` .08（フォーカスがある間は 1.5px `editor.prFieldFocus`（accent .6））・字の余白 上下 `editorPrFieldPadY` 5・左右 `editorPrFieldPadX` 9・プレースホルダ `editor.muted`（末尾省略）。返信欄と新しいコメントの欄の字は `type.editorPrReplyField` 12（行 18、改行ごとに伸びる）。操作の段は、左に案内、右に右寄せのボタンの並び（間 `editorPrButtonGap` 6）。1 行に収まらなければ、案内を上の行（末尾省略）、ボタンの並びを下の行に出し、ボタンの並びも 1 行に収まらなければ、ボタンの並びを複数の行に分ける——最後の行に主ボタンの側から入るだけ並べ、入らないボタンは、その上に足した行に並べる（どの行も右寄せ。案内の行には並べない）。案内は、すぐ公開する返信なら `type.editorPrThreadHint` 11 `editor.muted`、未送信のレビューへの返信なら点 6＋間 `editorPrHintDotGap` 5＋`type.editorPrThreadPending` 11 medium（点も字も `editor.waiting`）。ボタンは高さ `editorPrButton` 24・左右 `editorPrButtonPadX` 9・radius `editorPrButtonRadius` 6・字 `type.editorPrThreadButton` 11.5 で、3 つの姿——**主ボタン**（右端。地 `accent.primary`・字 `type.editorPrThreadPrimaryButton` semibold `accent.onAccent`・字の右 `editorPrKeyCapGap` 5 にキーの札「⌘↵」（高さ `editorPrKeyCap` 15・最小の幅 15・左右 `editorPrKeyCapPadX` 4・radius `editorPrKeyCapRadius` 5・地 黒 `opacity.editorLargeButtonKeyCap` .16・字 `type.editorPrThreadKeyCap` 9.5 semibold `accent.onAccent`））、**副ボタン**（地 `surfaceInk` `opacity.editorPrButtonFill` .08、ホバーで `editorPrButtonFillHover` .13・字 `text.primary`）、**字だけのボタン**（地なし・字 `text.secondary`、ホバーで地 `surfaceInk` .08 と `text.primary`）。送信中は、押したボタンの字の前に、スピナー（`editorPrSpinner` 10 角・線 `editorPrSpinnerStroke` 1.5 の 4 分の 3 の円弧・字の色・字との間 `editorPrSpinnerGap` 5）を置き、字を「送信中…」「追加中…」に替える。押せない姿（書き込みの最中・本文の無い欄のボタン）は色の α を `opacity.disabled` 倍。**箱の下端の帯**は、箱の内側の下端に、地（失敗は `editor.prFailureBand`（`danger` .12）、競合は `editor.prConflictBand`（`editor.waitingInk` .12）。下 2 角は箱の角に沿って丸い）と上辺の線 1px（失敗 `editor.prFailureBandLine`（`danger` .32）、競合 `editor.prConflictBandLine`（`editor.waitingInk` .35））、余白 上下 `editorPrBandPadY` 8・左右 `editorPrBandPadX` 12 で、文 `type.editorPrThreadBand` 11.5（行高 1.5・折り返す。失敗 `danger`・競合 `editor.waiting`）。置き場所の文（「このスレッドは現在の diff の行に付いていません」など）は、帯の上に `type.editorPrThreadHead` `editor.muted` の 1 行。**スレッドのある行**の地は `editor.prThreadRow`（accent .14。範囲のスレッドは範囲の全部の行）。**コメントの入口**は、PR の diff の行番号の列の左端に足す頭の列 24（`layout.editorPrMarkColumn`）に描く——コメントできる行の左端に線 3（`layout.editorPrMarkLineWidth`・`editor.prMarkLine`（accent .55）。行の高さいっぱいで、続く行は繋がる）、ポインタを乗せた行に ＋ 16×16（`layout.editorPrMarkButton`・radius 4・地 `accent.primary`・中の ＋ 10 線 1.5 `accentCheckStroke`。列の左右の中央・行の縦の中央。＋ の上に乗せても見え方は変えない）。**書いている範囲**（引いている間と、開いている欄の範囲）の行は、地 `editor.prDraftRow`（accent .22。追加・削除の地の代わり、記号はそのまま）と線 `accent.bright`。**範囲の欄の頭**は、箱の中の最初の行 34 に「42〜43 行にコメント」（`type.editorPrThreadHead`・`accent.bright`。1 行の欄には出さない）。**自分のコメントの「編集」「削除」**は字のボタン（Text button と同じ形——高さ 22・padding 0 7・radius 6・`type.editorTextButton` 11.5 `text.secondary`、hover は地 `surfaceInk` .08 と `text.primary`）で、コメントのメタの行の右に間 `editorPrCommentButtonGap` 8 で並べる（編集している間は「削除」だけ）。メタの行の左の並びは、その左端の手前（間 6）までに収め、収まらなければ、書いた人（末尾省略。1 字も入らなければ出さない）→ 相対時刻 → 未送信の札の順に譲る。編集の欄が在る間は、頭を押しても畳まない。**編集の欄**は本文の所に、上の空き 4・入力欄（`type.editorPrEditField` 12.5・行 20・上下の余白 4。箱は返信欄と同じ）・間 8・右寄せの「保存」（「レビューに追加」と同じ形）と「キャンセル」・下の空き 8。**提案の枠**は radius 8・枠 1px `borderInk` .15: 頭 24（padding 0 10・`type.editorPrSuggestionHead` mono 10.5 `editor.muted`・地 `surfaceInk` .045）に「提案」（行を消す提案は「提案: 行を削除」で、頭だけの枠）、行は高さ 18・地 `editor.prSuggestionRow`（`diff.added` .05）で、行番号の列 40（右寄せ・右 8・`type.editorLineNumber` `editor.lineNumber`）・＋ の列 20（中央・`diff.added`）・字 `type.editorPrThreadCode` `editor.text`。
- **PR bar parts**（PR の画面の上のバーの部品。→ [editor/shell](../spec/editor/shell.md#上のバー)）: 中ほどに、区切り線の後の PR の札（中ほどの札の素の姿。`#番号` `editor.muted`・先頭のブランチ名 `text.primary`・→ 12 `editor.muted`・ベースのブランチ名 `editor.muted`。押せない。広い順に「→ ベースつき → ブランチ名だけ → ブランチ名を省略」）、26 角のアイコンのボタンの再読込（`refresh`）と「GitHub で開く」（`openFile`）。右端に、右端の主な操作のボタン「レビュー」と、未送信のコメントがあれば固定の添え（吹き出し 12・数 `type.editorBarCount`・間 3・`editor.waiting`）。レビューのやりとりを読めるまでは押せない姿。
- **PR review popup**（レビューのポップアップ。見本の `.rpo`。→ [editor/pull-request-review](../spec/editor/pull-request-review.md)）: 地はポップアップの地の部品（幅・角丸・ガラス・影はポップアップの器）。承認を選べば `success`、変更を依頼を選べば `editor.waitingInk` を地の色（縁・上側の色づけ・外の光）に渡す。区分（padding 12 12 0・段の間 6）: 見出し `type.editorPrPopupHeading` `editor.muted`・左右 2。全体へのコメント欄の箱（padding 5 12・radius 9・地 `surfaceInk` .05・枠 1px `borderInk` .15）に、欄（`type.editorPrPopupField`・行の高さ 20・1 行のときの高さ `editorPrPopupFieldHeight` 30——上下 5。箱の余白と合わせて上下 10）。未送信のコメントの行（高さ 26・間 10・padding 0 8・radius 6・左右へ 6 はみ出す・hover の地 `surfaceInk` .05）: 場所の札（`type.editorPrPopupRef` `accent.bright`・地 `accent.primary` .2・radius 4・左右 6）と本文の先頭 1 行（`type.editorPrPopupRow` `text.secondary`・末尾省略）、保存していない編集があるコメントは右端に「編集中」の Tag。置けない行は札も本文も `editor.muted`（札の地は `surfaceInk` .2）。6 行を越えれば区分の中でスクロール。置けない未解決のスレッドの件数（`type.editorPrPopupRow` `editor.muted`、hover `editor.text`）。下端（padding 12・上の空き 12・上に 1px `borderInk` .15・間 10・右寄せ）: 種類（高さ 30・padding 0 11 0 9・radius 8・間 6・`type.editorPrPopupEvent` `text.secondary`・枠 1px `borderInk` .15・印 13 `editor.muted`。選んだ種類は `type.editorPrPopupEventSelected` `text.primary` に、中立は地 `surfaceInk` .1・枠 .3、承認は地 `success` .16・枠 .65・印 `success`、変更を依頼は地 `editor.waitingInk` .14・枠 .6・印 `editor.waiting`。選べない種類は `opacity.disabled`）と Large button「レビューを送信」＋ Key cap ⌘↵（地は種類の色、ほかは `accent.primary`。送れない間は押せない姿）。下端の帯（padding 9 14 10・地は色の .1・上に色の .3 の線・字は置き場の札と同じ 12・行高 1.55）: 送れない理由は `editor.muted`、送信の失敗は `danger`。
- **PR failure cards**（PR の画面の失敗の札。→ [editor/pull-request-panel](../spec/editor/pull-request-panel.md#出せない理由と失敗)）: 置き場の失敗の札の部品そのまま（読めていない・確認済み・送信の 3 種、上からこの順）。
- **Diff file header**（差分のファイルの見出し。見本の `.fh`。→ [editor/diff](../spec/editor/diff.md#見出し)）: 本体が diff の間、差分の並びの区画の上端に置く帯（エディターの面の並びが描く絵。並びの上端に留まる）。高さ `layout.editorDiffHeader` 36（下端の 1px hairline `opacity.editorDiffHeaderLine` .14 を含む。見本の `.fh.prop-fh` の `--line2`）・地 `surfaceInk` `opacity.editorDiffHeaderGround` .10（見本の地と ink の 9:1 の混色。Changes の全ステージ済み区画は地 `editor.diffHeaderStagedGround`・上下罫線 `editor.diffHeaderStagedLine`）・部品の間 `layout.editorDiffHeaderGap` 8・左の余白 `layout.editorDiffHeaderLeading` 12（PR は `editorDiffHeaderLeadingPullRequest` 18）・右の余白 `layout.editorDiffHeaderTrailing` 12。左から、（個別だけ）戻りボタン（Changes は Text button「一覧」〔印 `back`〕、PR は Text button「概要」〔印 `overview`〕。左右 `layout.editorDiffHeaderBackPadX` 6・字 `text.secondary`、hover で `text.primary`）と区切り線・（差分の並びが複数のファイルを並べるときだけ）折りたたみのトグル（`layout.editorDiffHeaderToggle` 18 角・角丸 `layout.editorDiffHeaderToggleRadius` 4。ホバーで `surfaceInk` α .08 の地。シェブロン `layout.editorDiffHeaderChevron` 14・線 `layout.editorDiffHeaderChevronStroke` 1.4・`editor.muted`、畳めば −90° 回す。見本の `.fh` のトグル）・（PR だけ）確認済みのチェック（14 角）・ファイルのアイコン（`layout.editorDiffHeaderFileIcon` 14）・パス（`type.editorDiffHeaderPath`。フォルダ `editor.muted`・頭から省く、ファイル名 `type.editorDiffHeaderName` `text.primary`・省かない。一覧ではパスが押せる場所で、ポインタが乗るとファイル名のベースラインから `layout.editorDiffHeaderUnderlineOffset` 2 下に下線）・印の丸（`layout.editorDiffHeaderDot` 7 の円。未保存は `text.primary`、ディスクが変わったは `editor.caution`。ファイル名との間 6）・状態の字（`type.editorDiffHeaderBadge`・幅 `layout.editorDiffHeaderBadge` 12・中央。色は Explorer の git バッジと同じ）・追加と削除の行数（`type.editorDiffHeaderLines`・間 6・`+N` `diff.added`・`−N` `diff.removed`。＋・− の記号でも区別する。0 の側は出さない）。右側は 1 つの部品列から幅の見積もりと配置を導き、どちらも右端へ寄せる——Changes はアイコンボタン列（ボタン寸法 `editorDiffHeaderIconButtonWidth` 24 × `Height` 22・角丸 `Radius` 5・アイコン `editorDiffHeaderIconGlyph` 15・間 `editorDiffHeaderActionGap` 4）として、ファイルのステージ状態に応じた操作（全ステージ済みは紫塗り `✓`〔ホバーで枠 `editor.diffHeaderStagedHoverBorder`・地 `editor.diffHeaderStageHover`・`−` へ切替〕、一部ステージ済みは進捗リング〔枠 `editorDiffHeaderProgressBox` 20・右余白 `Trailing` 2・径 `Size` 16・半径 `Radius` 5.5・トラック線 `TrackStroke` 2 `editor.diffHeaderProgressTrack`・進捗弧 `FillStroke` 2.2 `accent.primary`、テキスト変更ハンク比を 60 段階量子化〕＋ `−`〔解除〕＋ `＋`〔ステージ、通常地 `editor.diffHeaderStageFill`・ホバー `editor.diffHeaderStageHover`〕、未ステージは `↶`〔破棄、アイコン `editor.diffHeaderDiscardIcon`・ホバー地 `editor.diffHeaderDiscardHover` と `danger`〕＋ `＋`〔ステージ〕。該当操作が無いときは押せない姿か省略）と区切り線（1×`layout.editorDiffHeaderDivider` 16・左右 `editorDiffHeaderActionDividerInset` 3）とファイルを開くアイコンボタン（ホバー地 `editor.diffHeaderButtonHover`。作業ツリーにファイルとして無いときは押せない姿）。PR は（区切り線なし）「未解決 N」（未解決のスレッドが 1 つ以上のときだけ。吹き出しの印 `layout.editorDiffHeaderUnresolvedGlyph` 12 ＋間 `layout.editorDiffHeaderUnresolvedGap` 3 ＋字 `type.editorPrCount`、色は `editor.waiting`。押せない）・Text button「確認済みにする」「確認済みを外す」（個別だけ Key cap「v」付き）・Text button「開く」（印 `openExternal`。押せないときは Text button の押せない姿）。複数のファイルを並べるとき、先頭でない区画の見出しと、先頭に概要の区画を置くときの先頭のファイルの見出しは、上端にも同じ hairline を引く。帯の下の影は面の並びが落とす（→ [editor/code](../spec/editor/code.md#テキスト面metal)）。押してもフォーカスを取らない。
- **Diff body**（→ [editor/diff](../spec/editor/diff.md)）: 本体はコードビューと同じ字・行高 18・上 4・地なし（chrome の veil を透かす）。本体の幅が `layout.editorDiffSideWidth` 1000 以上なら並列、未満ならインライン（保存しない）。行番号の字はコードビューと同じ `editor.lineNumber`。番号の列 1 つは最小 44（`layout.editorDiffNumber`。収まらなければ広がる）で、番号の右の余白はインライン 6・並列 8。インラインは 〔Changes は操作ガター 52〕｜旧番号｜新番号｜記号の列 18（＋ `diff.added` / − `diff.removed`）｜本文、並列は各側 番号 1 列｜本文で（PR の diff は、どちらも番号の左に頭の列 24 を足す → PR comments）、2 面の境は Changes が幅 `layout.editorDiffActionGutter` 52 の操作ガター（左右 1px 線 `editor.diffGutterLine`）、PR が 1px `borderInk` .07（light ×1.4）。左右の面の幅は既定で等分、PR は境の上の当たり `layout.editorDiffDividerHandle` 9（境の線を跨ぐ・左右リサイズのポインタ）、Changes は並列中央操作ガターのボタン・帯以外の余白全体がドラッグ当たりとなり、引くと比が変わり、ダブルクリックで等分に戻る。当たりにポインタが載っている間とドラッグ中は、PR は境の中央に `accent.primary` の線（`layout.editorResizeHighlight` 2.5）、Changes は中央操作ガターの左右両辺に 1px の `editor.diffGutterResizeHighlight`（畳み帯・飾り帯の縦区間を差し引く）を重ねる。左の面の幅は、境の幅を除いた本体の幅の 20〜80% に収まる。行の地は追加 `diff.added`・削除 `diff.removed` の α `opacity.editorDiffRow`（.12）、ステージ済みハンクは下地 `editor.diffStagedHunkGround`、詰め物（並列で、片側にしか無い行の反対側の空き）は斜線の模様——右上がり 45 度・線の太さ `layout.editorDiffHatchLine` 1・線の間隔 `layout.editorDiffHatchSpacing` 6（どちらも線に直角の向き）・線の色 `editor.diffHatch`・地は塗らない——で、どれも行番号の列の左端から面の右端（縦スクロールバーの列の下）まで。斜線は本文と一緒にスクロールし、装置の画素の格子の上の整数の模様として描く（2x で横の周期 17px・線の横の幅 3px、1x で 8px・1px）。**字は全部の行を普通のファイルと同じ構文色**で描く（§3）。空白の点も普通のファイルと同じ。ミニマップ・git の印の列・スクロールバーの git の印は持たない。スクロールバーは差分の並びが持ち、縦は右端の 1 本、横は下端の 1 本（高さ `layout.editorHorizontalScrollbar` 12、縦のつまみの列を除いた幅の中を動く。折り返さない面の行が本体の幅を超える間だけ出る）。つまみの色・最小の長さ・現れ方と消え方はコードビューと同じ。表示できないときの一文は見出しの下に、`type.editorDiffNotice` 12・行高 ×`type.editorDiffNoticeLineHeight` 1.5・`editor.muted`・余白 上下 `layout.editorDiffNoticePadY` 16・左右 `layout.editorDiffNoticePadX` 18 で、並びの幅で折り返す（見本の `.prop-empty-stream`）。差分をまだ作っていない区画の中身は、見積もりの高さ `layout.editorDiffEstimate` 240 の空き。**Changes の操作ガターと変更行選択**: 幅 `editorDiffActionGutter` 52（インラインは左端で右 1px 線のみ、並列は中央で左右 1px 線）。ステージ済みハンクの区間は塗り `editor.diffGutterStagedFill`・罫線 `editor.diffGutterAccentLine`、選択中行の区間は塗り `editor.diffGutterSelectedFill`・罫線 `editor.diffGutterAccentLine`。ボタンはハンク先頭行（選択時は選択行先頭行）の 1 段目に 2 スロット固定配置（寸法 `editorDiffGutterButtonWidth` 20 × `Height` 18・間 `Gap` 4・角丸 `Radius` 4・アイコン `editorDiffGutterIcon` 14）: 左スロットに破棄 `↶`（通常 `editor.diffGutterDiscardIcon`・ホバー地 `editor.diffGutterDiscardHover` と `danger`）、右スロットにステージ `＋`（通常地 `editor.diffGutterStageFill`・枠 `StageBorder`・ホバー地 `accent.primary` と `on.accent`、選択時は常時 `accent.primary` 塗り・ホバー `accent.bright`）またはステージ済み `✓`（通常地 `accent.primary` と `on.accent`・ホバーで地 `editor.diffGutterUnstageHover`・枠 `Border`・`accent.bright` の `−` へ切替）。変更行の番号列にポインタが載ると番号背景 `editor.diffNumberSelectHover`、選択された変更行は行全体に `editor.diffSelectedRowOverlay`・番号背景 `editor.diffSelectedNumberBackground`・番号文字 `editor.diffSelectedNumberText`。**3 層差分の重なり 2 ステップ連結**（「すべての変更」の重なり箇所）: 上段見出し（高さ `editorDiffStepCap` 20・地 `editor.diffStepStagedCapGround`・上 1px 実線 `editor.diffStepStagedLine`・左バー `editorDiffStepBar` 3 `accent.primary`・左余白 `editorDiffStepLeading` 16・チェック印 `editorDiffStepGlyph` 12〔線 `editorDiffStepGlyphStroke` 1.8・`accent.bright`〕＋間 `editorDiffStepGlyphGap` 6＋主見出し `type.editorDiffStepTitle` `accent.bright`＋間 `editorDiffStepSubtitleGap` 8＋副題 `type.editorDiffStepSubtitle` `editor.muted`・右余白 `editorDiffStepTrailing` 12・右注記 `type.editorDiffStepTrailing` `editor.muted`）→ 上段コード行（下地 `editor.diffStepStagedGround` の上に追加 `editor.diffStepStagedAddedRow` / 削除 `editor.diffStepStagedRemovedRow` / 斜線ハッチを重ね、並列左とインラインに左端バー `editorDiffStepBar` 3 `accent.primary`）→ 下段見出し（高さ `editorDiffStepCap` 20・地 `editor.diffStepUnstagedCapGround`・上 1px 破線 `editor.diffStepStagedLine`〔線 `editorDiffStepDashOn` 3 / 空き `editorDiffStepDashOff` 3〕・左バー `editorDiffStepBar` 3 `editor.diffStepUnstagedBar`・アイコンなし・主見出し `text.secondary`・副題と右注記 `editor.muted`）→ 下段コード行（通常の追加/削除地・並列左とインラインに左端バー `editorDiffStepBar` 3 `editor.diffStepUnstagedBar`）→ ブロック下端線（高さ 1・`editor.diffStepBlockBottomLine`）。並列では見出し帯と下端線を左右の面と中央境・中央ガターを跨いで全幅 1 本で描き（通常罫線と中央ガターの縦線・リサイズ強調線は帯の縦区間を差し引く）、左見出しと右注記の間が 8pt 未満の幅では右注記を省略する。
- **Diff selection banner**（Changes の変更行選択中だけ本体上端に差し込む操作帯。→ [editor/diff](../spec/editor/diff.md#ガターと見出しのステージ操作)）: 高さ `layout.editorDiffSelectionBanner` 32・左右余白 `PadX` 14・間 `Gap` 8・地 `editor.diffSelectionBannerGround`・下端 1px 罫線 `editor.diffSelectionBannerLine`。左から選択件数 `type.editorDiffSelectionBanner` `text.primary`・主ボタン（高さ `editorTextButton` 22・左右 `editorTextButtonPadX` 7・角丸 `Radius` 6・地 `accent.primary`〔ホバー `accent.bright`〕・字 `type.editorDiffSelectionBannerPrimary` `on.accent`）・（未ステージ選択時だけ）Text button「破棄」・Text button「選択を解除」。幅が足りないときは「破棄」と「選択を解除」を保護しつつ、件数省略 → 主ボタン末尾省略の順に 3 段階で縮退する。押してもフォーカスを取らない。
- **Diff fold band**（diff の畳んだ未変更行の帯。見本の `.ex`。→ [editor/diff](../spec/editor/diff.md#未変更行の畳み)）: 面の幅いっぱい（行番号の列の左端から面の右端まで。並列では左右の面と中央境・中央ガターを跨ぐ全幅 1 本）・高さ `layout.editorDiffFold` 22（上下の 1px `editor.diffFoldLine` を含む）・地 `editor.diffFoldGround`。左から `layout.editorDiffFoldLeading` 22 の所にアイコン（上下へ開く 2 つの山形。`layout.editorDiffFoldGlyph` 14 角・線 `layout.editorDiffFoldGlyphStroke` 1.4・`editor.muted`）、その右 `layout.editorDiffFoldLabelInset` 13（見本の間 6 と字のボタンの左の余白 7）に「未変更の N 行を表示」（`type.editorDiffFold`・`text.secondary`）。帯の全体が 1 つの押せる場所で、ホバーで地が `editor.diffFoldHover`、アイコンと字が `text.primary`。並列でも左面・中央境・右面のどの横位置でも 1 本の帯としてホバーと押下が連続する。
- **Board（自動化のウィジェット）**: 画面の構成と契約は [chrome/board](../spec/chrome/board.md) が持ち、寸法・トークンの値はボードのビュー（`Sources/Orbe/Features/Board/`）が持つ。
- **Browser layer（内蔵ブラウザ Z=2。→ [browser/core](../spec/browser/core.md)・[browser/chrome](../spec/browser/chrome.md)）**: ツールバー地と本体地は常に不透明度 100% の `bg.base`、サイドバー地は不透明度 100% の `browser.sidebarBg`（いずれも `ChromeTranslucency` 非適用）。ツールバーは高さ `layout.browserBar` 36（下端 1px `browser.barBorder` を含む）・左 8 / 右 10・gap 4 で、左から サイドバー開閉（開時 ON）・戻る・進む・再読込/停止（各 26 角 radius 7・無効時 `opacity.browserButtonDisabled` .35・ホバー `surfaceInk` .07・ON `surfaceInk` .09）・URL 欄（高さ 26・幅可変で狭幅時は 0 まで縮小し主要ボタン 6 つを切らない・編集中は他ボタンを 0×0 へ畳み左右余白 8 で全幅展開・radius 7・左右 4・地 `surfaceInk` .055 / ホバー・編集 .08・枠 `surfaceInk` .05 / 編集 `accent.primary` .65・等幅 12pt でホスト `text.primary` / パス `text.muted`・HTTPS 鍵 12・底面 2pt 進捗バー `accent.primary`）・全面 Peek ピル（`⌥` Key cap 地 `accent.primary` / 印 `on.accent`＋`type.browserPeekPill` `text.primary`。URL 欄へ `layout.browserURLPeekMinWidth` 120 を確保できない狭幅では省略）・Console ボタン（`>_` アイコン＋エラー件数 1 件以上時のみ `danger` / `browser.consoleBadgeBg` 赤バッジ上限 `99+`。URL 欄へ `layout.browserURLConsoleMinWidth` 72 を確保できない狭幅では省略）・全面⇄右シート切替ボタン（右シート時 ON）・`⋯` メニューボタン（開時 ON）。**サイドバー**は幅 `layout.browserSidebarWidth` 256・右端 1px `browser.barBorder` で、ブラウザ幅 `layout.browserSidebarInlineThreshold` 520 以上は本文と横並び、未満は暗幕 `browser.sidebarScrim` と右落ち影（`browser.shadowTint`）を伴うオーバーレイ配置。ヘッダ 40（スペース名 `type.browserSidebarSpaceTitle`＋右端プロファイルピル高さ 20 最大幅 104）・最上部スロット（自由スペース＝4 列 Favorites タイル高さ 44 radius 9・アクティブ `selectionFill`＋`accent.primary` .55 1.5pt 枠／ローカルスペース＝Worktree localhost `LIVE` セクション。0 件時は非表示、1 件以上時は見出し高さ 20〔`layout.browserLiveHeaderDot` 5・`LIVE` `browser.liveBadgeText`〔全停止時 `text.muted`〕・1px `browser.barBorder`・`AUTO · N`〕＋1 列コンパクトカード高さ `layout.browserLiveCardHeight` 44 radius `layout.browserLiveCardRadius` 9。1 行目に状態ドット `layout.browserLiveDot` 6〔稼働中＝`browser.liveDot` 塗り円＋発光影／停止中＝`text.muted` 中抜きリングで色と形の双方で識別〕＋`type.browserLiveHost` ホスト:ポート LTR 固定＋停止中のみ右端に「停止」ラベルまたはホバー時 18 角削除ボタン、2 行目に `type.browserSidebarMeta` worktree 名。停止カード全体は `opacity.browserLiveStopped` .55 で沈め、選択中は Favorites と同体系の `selectionFill`＋`accent.primary` .55 1.5pt 枠）・`PINNED` / `TODAY` タブ行（高さ 30 radius 7・モノグラムチップ 17 角・選択 `selectionFill`・ホバー `surfaceInk` .06）・進行中ダウンロードがある間だけ下端切替バー直上に出る進捗カード・下端スペース切替バー高さ 42（自由スペース 30×28＋右下 6pt プロファイル色ドット・追加 26×28〔最大 3 枠＋追加ボタンを押し出さない最小幅を確保〕・右端ローカルスペース最大幅 112。稼働中 `LIVE` が 1 件以上ある間だけ右端に `layout.browserLiveSwitcherDot` 4.5 緑ドット＋`type.browserLiveCount` 件数のカプセルピル `browser.livePillBg` を `.fixedSize()` 保護して添える）。**ページ内検索バー（`⌘F`）**は本文領域上端に高さ `layout.browserFindBarHeight` 32・沈み地 `browser.sunken`・下端 `accent.primary` .45 罫線で配置し、ページ内一致を CSS Custom Highlight API（全一致黄 `#ffe484` / 現在一致橙 `#f59e0b`）で強調する。**Console / Network ドロワー（`⌘⌥I`）**は本文領域幅 `layout.browserConsoleWideThreshold` 680 以上なら右側幅 `layout.browserConsoleRightWidth` 368、未満なら下部高さ `layout.browserConsoleBottomMinHeight` 160〜`layout.browserConsoleBottomMaxHeight` 320 へ配置し、ヘッダ 34・ログ行（エラー `browser.consoleRowErrorBg` / 警告 `browser.consoleRowWarnBg`）・評価欄 32・MCP 公開状態フッタ 28（`browser.sunken`）で構成する。**ビュー内ポップオーバー**は `GlassPanel(.popup)`（角丸 `layout.browserPopoverRadius` 12・プロファイル基準幅 296 / 自由スペース基準幅 272 / `⋯` メニュー基準幅 284 / ダウンロード基準幅 320）をブラウザ本体領域内に収め、自然高さにフィットさせつつ溢れる高さでのみ縦スクロールする。**ビュー内 JS ダイアログ**は `browser.dialogScrim` 暗幕の中央に最大幅 `layout.browserDialogMaxWidth` 420・角丸 `layout.browserDialogRadius` 14 の `GlassPanel(.popup)` カードで提示する。**トースト**は右下に全辺余白 `layout.browserToastMargin` 16・角丸 `layout.browserToastRadius` 10 の非対話（`hitTest = nil`）カードで一時表示する。**外部転送案内カード**は `bg.base` 地の中央に最大幅 `layout.browserHandoffCardMaxWidth` 460・角丸 `layout.browserHandoffCardRadius` 16（地 `browser.handoffCardBg`・枠 `browser.handoffCardBorder`）で配置し、バッジ（地 `browser.handoffBadgeBg`・`type.browserHandoffBadge`）・見出し（`type.browserHandoffTitle`）・URL ボックス（`browser.sunken`）・ルール切替行（地 `browser.handoffRuleFill`・角丸 `layout.browserHandoffRuleRadius` 10）・高さ `layout.browserHandoffButtonHeight` 32 のアクションボタン（収まる幅では横並び、収まらない幅では縦積みへ自動切替、外側余白は `layout.browserHandoffNarrowThreshold` 420 未満で縮める）で構成する。**新しいタブ画面**は `bg.base` 地の中央縦組みで、`OrbeMark` 36・URL 入力欄（最大幅 520×高さ 42 radius 11）・クイックアクセスタイル（72×64 radius 11）・最近閉じたタブ行（高さ 30）で構成する。右シートの左端外側に 1px 線（`browser.sheetBorderFocus` / `Soft`）と左落ち影（`browser.shadowTint`）、左端内側に 9pt ドラッグ当たり（ホバー・ドラッグ中のみ左端 2pt `browser.resizeLine`）。非フォーカス時は左落ち影を浅くし、ツールバー子要素のみ `opacity.browserBarInactive` .68 へ落ち着かせる（シート上ホバーまたはフォーカスで 1.0・通常影へ復帰）。右シートかつ真のブラウザ焦点かつ非 Peek 時のみ、左層へ `browser.leftVeil` を掛ける。右シート Peek 時はシート全体を隠し右端 2pt `browser.peekRail` のみ残す。全面 Peek 時は 36pt バーを 100% 不透明のまま残し、バーより下を透明化する。
- **Harness stream（ハーネス単一ストリーム Z=0。→ [agent/harness-stream](../spec/agent/harness-stream.md)）**: 透過地はルート 1 箇所のみ `ChromeTranslucency.baseFill` を敷き、二重 veil を避ける。単一カラム最大幅 `layout.harnessStreamMaxWidth` 740・左右余白 24 で中央寄せし、サイドバーと常設の上部ヘッダーを持たない。子・孫セッション閲覧時のみスクロール領域直上にパンくずバー（下端 1px `surface.1`、各ノードは全 10 状態の自作グリフ、現在ノードは `type.harnessBreadcrumbCurrent` と `type.harnessToolbarBadge` の状態ピル、休止は状態ピルと直交する別表記）を固定表示する。ユーザー発話は角丸 `layout.harnessUserCardRadius` 10 のカード（`harness.userSurface` 地・`harness.userSurfaceBorder` 1px 枠・上端 `harness.userSurfaceHighlight`・本文 `harness.userTextStrong`）とし、Assistant 本文・ログ行はカードを持たずキャンバスへ直接 `layout.harnessStreamBodyInset` 4 で置く。生成中は最終行直後へ `state.working` の点滅キャレット（1.5×14・角丸 1）を描き、完了メタ行は `type.harnessMeta`・`harness.textSubtle`（`opacity.harnessTurnMeta`）で塗りを持たない。枠なしの 1 行折りたたみログは自作グリフ（`StatusGlyph` / `MarkGlyph` の `.chevronRight`・`.chevronDown`・`.success`［`harness.textSubtle`］・`.failure`・`.warning`）で状態を表し、ホバー地は `surfaceInk` の `opacity.harnessLogRowHover`、展開ボディは左端 1px `harness.logGuide` 罫線付きで表示する。展開 diff は追加を `diff.added`＋`harness.diffAddedBg`、削除を `diff.removed`＋`harness.diffRemovedBg` で塗り、コード本文は等幅 `text.primary` とする。日本語の文言はすべてサンセリフ、コマンド・モデル名・キー案内・経過秒など機械的な文字列だけを等幅で描く。**浮遊コンポーザーカード**は角丸 `layout.harnessComposerCardRadius` 14・`harness.composerBg` 地・上端 `harness.composerInnerShimmer`・`harness.composerShadow` 影で、外枠は待機 `harness.composerBorder`／入力欄焦点時 `harness.composerBorderFocus`＋外輪 `harness.composerFocusHalo`／稼働時 `harness.composerLiveBorder`＋`harness.composerLiveHalo`／確認待ち時 `harness.composerWaitingBorder`＋`harness.composerWaitingHalo` に切り替える（面全体の待ち色塗り・外側の囲いは使わない）。カード全体はクリップせず、上段だけを上側角丸の形でクリップする。上段のライブキャップは `harness.liveCapBg` 地に上端 2px の `state.working` ライン（`harness.liveCapSheen` の光流が `motion.harnessLiveSheen` 2.4s 周期で流れる）・フェーズ語 `type.harnessLivePhase`・詳細（散文 `type.harnessLiveDetailProse`／ツール `type.harnessLiveDetailCode`）・経過秒 `type.harnessLiveElapsed`・並列子チップ（高さ 21・角丸 5、ホバー枠 `accent.primary` の `opacity.harnessChipHoverBorder`）を 1 行に並べる。**確認カード**は上段として上端 2px の `state.waiting` ライン（非焦点時 `opacity.harnessWaitingAccentUnfocused`）を持ち、見出し `type.harnessInquiryHeader`・発生元と裏稼働リンク `type.harnessInquirySource`・コマンド面（`harness.codeBg`・角丸 7・`type.harnessInquiryCommand`）を枠なしで並べる。質問型の選択行は `selectionFill`・ホバーは `hoverFill`、複数選択チェックボックスは `accent.primary` 塗り＋`MarkGlyph(.success, color: accentCheckStroke)`、許可型の確認材料コンテナは最大高 220、ボタン群は高さ 26 で折り返し配置（各ボタン最大幅 240・末尾省略）し右端に等幅のキー案内を置く。`.allowOnce` 主（`accent.primary` 塗り・ホバー `accent.bright`）・`.allowAlways`/`.unknown` 副（`surfaceInk` の `opacity.harnessButtonSecondary`／ホバー `opacity.harnessButtonSecondaryHover`）・`.rejectOnce`/`.rejectAlways` 危険（透明地・`text.muted` 文字、ホバー時のみ `danger` 文字＋`tint.red` 地）とし、キーボード選択中は 2px `accent.focus` 枠を付ける。**入力欄とツールバー**は自動伸縮入力欄（`type.harnessComposerInput`・行高 21・最大 6 行）の下に、`<CLI> · <モデル>`（`type.harnessToolbarMono`）・承認ポリシー（`type.harnessToolbar`、`すべて許可` は `danger` 文字＋`harness.bannerDangerBg` 地＋枠 `opacity.harnessDangerWarningBorder` のピル、残存注意は `state.waiting` のピル）・セッション数を左に、送信（待機時 `harness.sendIdleBg`＋`harness.sendIdleFg`、入力ありで `accent.primary`）または停止（`danger` の 6.5 角の四角＋「停止」、`tint.red` 地・`danger` の `opacity.harnessStopBorder` 枠）を右に置く。予約入力行はカード内の全幅の区切り行とする。`/` 補完ポップアップは `GlassPanel(.popup)`（角丸 `md`・最大高 230、上書き印は `MarkGlyph(.arrowUp)`）で、カード外枠や上段より手前の層として入力欄の直上に浮遊させる。ツールバーの 3 操作は対応するポップオーバーが開いている間、開状態の面を敷く。**カード直結ポップオーバー**（モデル・承認ポリシー・セッション・Usage）は暗幕なしの `GlassPanel(.popup)`（角丸 `layout.harnessPopoverRadius` 11、幅はモデル 356・承認ポリシー 278・セッション 320・Usage 326）で、カードとの間隔 8（Usage はフッター帯から 6）を空けて吸着させ、一覧は最大 310 で内部スクロールする。行の選択は `selectionFill`、無効行は `opacity.harnessPopoverRowDisabled`、現在値は `accent.bright` のチェック、`既定` は accent のタグ、上端の状態帯は失敗 `danger`・切替中スピナー・切替不可 `state.waiting` とする。**Usage フッター帯**はカードの 6 下に置き、普段は透明、ホバー・開状態だけ `surfaceInk` の `opacity.harnessUsageFooterHover` / `harnessUsageFooterOpen` を敷く。リング（11.5・線 1.9）とミニバー（30×3.5、`harness.usageBarTrack` / `harness.usageBarFill`）は閾値を超えたときだけ `state.waiting` / `danger` に染め、残量を「残」と書かない。**親 CLI 切替の境界線**は左右 1px の `surface1` 線の中央へ `type.harnessHandoffLabel` の見出しと `MarkGlyph(.arrowRight)`・開閉印を置き、展開時は左ガイド線付きの要約（`type.harnessHandoffDetail`）を出す。
- **Empty state**: 中央・`type.body`・`text.muted` の一文＋必要なら `type.meta` ヒント。装飾なし。**エディター面**の空・使えないときの表示（→ [editor/faces](../spec/editor/faces.md)）: 本体は、下 60 を除いた範囲の中央に、見出し `type.editorEmptyTitle` `text.secondary`、その 6 下に案内の一文 `type.editorEmptyText` `editor.muted`（中央揃え・左右 padding 16・折り返す）。ボタンは一文の 18 下（高さ 30・padding 0 14・radius 8。主は地 `accent.primary`・字 `type.editorEmptyButton` `on.accent`、主でないものは地 `surfaceInk` .08・字 `type.editorEmptyText` `text.primary`。押せない間は `Opacity.disabled`）。ショートカットの行は見出しの 14 下から行の間 6（案内 `type.editorEmptyText` `editor.muted` と、8 右に Key cap（字））。左の列の一言は、パネルの上端（検索のパネルは題の行の下）に `type.editorSidebarNote` `editor.muted`・中央・padding 22 14。**ボード**の空状態は一文だけで、`type.editorLead`・`text.muted`。

### 5.1 chrome（2 段 28+28・TopBar＋TabBar）

- **TopBar（上段 28px）**: 背景透明（最背面の chromeBg＋ambient が見える）・**罫線なし**。左 padding 16＋信号機の柱 80px。縦位置は信号機 close ボタン中央へ整列。空白は窓ドラッグ面。
  - 左: `workspace名`（mono 11・`text.primary`）。build-id・現在地は名前の後に後置（→§9）。現在地は見せているもの（端末で見せている／エディターで見せている。透かしはエディター）に従い、トーン付きの断片列——端末で見せていれば cwd 1 本（`text.muted`）、エディターで見せていれば、Files は根（`text.muted`）＋ 相対パス（`statusText`）、根の外の文書は絶対パス 1 本（`statusText`）、文書が無ければ根だけ、Changes は根だけ、PR は `PR #N`（`accent.bright`）＋ ` · `・根（`text.muted`）。
  - 右: ステータスストリップ（§4 の書式）＋TopBar 設定歯車（§5）・右 padding 16。
- **窓が main でない間（退いた姿）**: chrome だけが退き、端末・エディターの本文の濃さは変えない。切り替えは即時（アニメーションなし）。
  - グロー（BackgroundGlow のラジアル 2 枚）を描かない。不透明時の `bg.base` の地は残す。
  - workspace 名 `text.muted`。現在地は 2 トーンの強弱を保って一段沈める——弱い断片 `text.mutedInactive`・強い断片と `PR #N` は `text.muted`。ストリップの件数 `text.muted`（idle の減光は残す）。TopBar 設定歯車は `text.mutedInactive`（ホバー時は `text.primary`）。
  - 選択セル＝地 `tab.activeBgInactive`・文字と家のアイコン `text.primary`・グリフは通常の状態色（done の check 線も既定の `checkStroke`）。改名中の入力欄の文字も `text.primary`。非選択セルの文字 `text.muted`。
  - 状態グリフの色・build-id・連内「＋」・`worktree` ボタン・連の地／枠／識別バー・区切り線・挿入キャレットは変えない。
- **TabBar（下段 28px・全幅セグメント行）**: 地 `tab.rowBg`・padding 上下 3・左右 5・セグメント間 gap 5（行の端の隙間はセグメント間と同じリズム）。器とセルは §5 Tab 契約。行に収まらないときは**行内の全セル**が幅に比例して縮み（床 40・器ではなく行が再配分の単位）、それ以下は横スクロール。選んでいるタブの連の右端に連内「＋」（§5）、行の末尾に `worktree` ボタン（→§9）——高さ 22・左右余白 8・radius 4・破線枠 1px `createDashBorder`・地なし・ブランチの線画 11pt と `worktree`（chrome 11pt mono・訳さない）を間隔 5・`text.secondary`。ポインタが乗っている間は地 `hoverFill`・`text.primary`・枠 `accent.primary` 50%。並び替えのドラッグ中は挿入先に幅 2 の縦キャレット `accent.bright`（識別色の地の上に立つ）。

---

## 6. Swift 実装

`Sources/Orbe/DesignSystem/DesignTokens.swift` が値の SSOT。`NSColor(name:dynamicProvider:)` で dark/light を自動出し分け、`.xcassets` 不要。

```swift
label.font = Theme.Typography.label
label.textColor = Theme.Color.textSecondary
rowView.layer?.backgroundColor = Theme.Color.selectionFill.cgColor   // 選択行
```

SwiftUI は `Color.theme.x` / `Font.theme.x`（`DesignTokens+SwiftUI.swift` のミラー）。余白・角丸・線・モーションは CGFloat/Double なので `Theme.Space.bar` / `Theme.Motion.spin` 等を直接使う。

---

## 7. 命名・バージョニング

- token id は `domain.role`（`text.secondary`）。Swift は `Theme.<Domain>.<roleCamel>`（`Theme.Color.textSecondary`）。`tokens.json` と1対1。
- appearances は `dark` / `light`。新トークンは semantic（役割）で足し、生 hex を component に書かない。原始パレットを増やすときは、識別色は `OrbePalette.swift`・chrome は `DesignTokens.swift` に定義を足し、本書と `tokens.json` へ反映する。
- バージョンは `docs/design/tokens.json` の `$meta.version`（semver）。0.x の間は役割の追加/削除も minor、値変更は patch。1.0 は役割集合の安定を宣言するときに上げる。本書冒頭の日付も更新する。

---

## 8. ターミナル本体（Ghostty）

中央ターミナル（Ghostty が描く Metal レイヤー）も chrome の外観に寄せる。色は chrome のトークンとは別レイヤー（Ghostty の named theme）で持ち、`theme = light:OrbeLight,dark:OrbeDark`（バンドル `Contents/Resources/ghostty/themes/` はこの2枚のみ・出所 `app/themes/`）に固定。

- **配色**: ANSI 16 色＋端末 bg/fg/cursor/selection は識別色 SSOT `OrbePalette.swift` が持ち、`renderConf` が conf 2枚（`app/themes/OrbeDark` / `OrbeLight`）を生成する（手写しの転写なし）。16 色は確定配色値。dark は **VS Code Dark+ のシンタックストークン色**を ANSI スロットへ再配置したもの（VS Code の `terminal.ansi*` とは別物）、light は無彩色ランプ 0/7/15 が **Catppuccin Latte** 由来（8 のみ AA 是正）で有彩色 1–6 は light 背景向けに決めた値。chrome と共有するアンカーは 背景 `chromeBg`（`#171420`/light `#fcfbfe`）・前景 `chromeText`（`#e6e1f0`/`#3a3151`）・カーソル `accent`（`#9068f0`/`#6d43d8`）・黄 `conflict`（3・11）で、dark/light とも端末 ink と同値。light の bright 赤/緑/黄（9–14）は normal（1–6）のミラー。ink スロット {1-6,8-14} は原則 各モードの背景に対し WCAG AA 4.5 以上（構造色 0/7/15 は最暗/最明淡色として ANSI 慣習で対象外）。ただし確定値の一部は 4.5 に満たず、人が承認済みの確定値を優先してゲートから除外する（`OrbePalette.aaExemptDark/Light`＝dark 8・light 1/2/3/9/10/11）。`swift test`（`OrbePaletteTests`）が除外外の ink のコントラストと conf の drift（SSOT からの再生成＝コミット済み）を検証し、回帰と転写ドリフトをコミット不能にする。
- **テーマ選択**: ユーザーが選べるのは **Auto / Dark / Light の外観スイッチ**（`ThemeMode`・`NSApp.appearance` 経由で chrome とターミナルが揃って切替）だけで、ターミナル配色自体は選べない。gui.conf が上記 theme 行を常時吐き、`~/.config/ghostty` の theme 指定を無効化する。
- **カーソル**: 電紫のブロック（`cursor-style = block`＋テーマの `cursor-color`＝accent）＋点滅 ON/OFF は設定パレット。点滅周期は Ghostty ハードコードの標準 600ms（chrome の `blink` 1.1s（§2.5）とは周期が異なるが、エンジンを fork しない方針で受容）。
- **背景透過**: 既定 `background-opacity = 0.9`。半透明の端末越しに AppShell 最背面の accent＋working glow が中央へ滲む。ユーザーが設定パレットで不透明度を明示すると層3（`gui.conf`）が後勝ちする。

---

## 9. 設計判断（機能維持のための上乗せ）

「装飾は最小」（§1）を貫くと落ちてしまうが、実運用に要る要素。削らず、Orbe の様式に沿った形で吸収している。

- **cwd / build-id**（TopBar 左・workspace 名の後に muted）
- **連内「＋」と `worktree` ボタン**（今の連にタブを足す入口と、別の worktree で開く入口。前者は連の器の中、後者は行末尾の破線枠）
- **タブの横スクロール**（min-width 0 まで潰さず min 40 で止め、溢れは横スクロール——可読性を優先）
- **補完のグループ見出し・フッターヒント・スクロールつまみ**（候補パネルの基本形は素のリスト）
- **パレットの drillIn・breadcrumb・フッターヒント**
- **設定パレット**（独立した Settings 画面は持たず、パレット形式のまま寸法・様式だけを揃える。テーマの選択肢は Auto / Dark / Light の 3 択）
