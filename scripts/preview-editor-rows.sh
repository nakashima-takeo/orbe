#!/usr/bin/env bash
# 差し込みと並列の 2 面と PR の返信欄と diff の一覧を人が判定する試しの場（テスト側。製品には何も足さない）。既定の型は、ミニマップを出さない文書に、
# 試しのスレッド（PR のスレッドの構成——枠・影・頭・アバター・折り返す本文とインラインコード・関連コミット・返信の
# 入力欄とボタン）と文書に無い行を差し込んだエディターの窓を画面に出し、前面に置く。画面のロックを外して回す。通常の swift test と CI では skip
# （EditorRowsTrialTests）。
#
#   scripts/preview-editor-rows.sh [秒数]       → 200KB の文書の窓を秒数（既定 180）置き、人がトラックパッドとキーボードで
#                                                 触る（速く・はじいて・端で弾ませるスクロール、窓の幅、入力欄の日本語と
#                                                 候補窓、スレッドの文の選択とコピー、ボタンのホバーと押下）
#   scripts/preview-editor-rows.sh --side [秒数] → 並列の diff の 2 面を、面の並びの左右の面の区画に載せて秒数（既定 180）
#                                                 置き、人がどちらの面の上でもトラックパッドで速く・はじいて・端で弾ませて
#                                                 動かし、境を引き、窓の下の「並びを置き直す」で両面の並びを同じ周で置き直す
#   scripts/preview-editor-rows.sh --side-synthetic [画面の番号]
#                                              → 同じ並びの左右の面それぞれの上へ、マウスのホイールとトラックパッドの
#                                                ドラッグとはじきを窓の配りに通して流し（はじきの momentum は始まりを
#                                                受けた view へ直接）、並びが動くかを確かめる
#                                                （画面の番号は NSScreen.screens の添字。外部ディスプレイなら 1）
#   scripts/preview-editor-rows.sh --list [秒数] → diff の fixture の一覧（先頭に試しの絵の区画、続いて作業ツリーの変更・
#                                                 長い行の Markdown・削除の多い区間・新しいファイル・バイナリ）を pane ごと
#                                                 秒数（既定 180）置き、人がスクロールの手触り（速く・はじく・端の弾み）・
#                                                 見出しの留まりとトグル・区画をまたぐ押下と選択・区画の中での編集と日本語
#                                                 入力と ⌘S・窓の幅でのインラインと並列の切り替えと境を触る
#   scripts/preview-editor-rows.sh --pr [答え方] [秒数]
#                                              → fixture の PR（未送信のレビューが無い所から始める）の diff を秒数（既定 180）
#                                                置き、人が返信欄を触る（フォーカスを入れたときに操作の段が開く動き、送信中の
#                                                見え方、失敗と競合の帯、競合の後の ⌘↵、日本語入力の変換中の ⌘↵、窓の幅を
#                                                変えたときの操作の段の折り返し）。書き込みは本物の GitHub に届かない。答え方は
#                                                succeed（既定）・hold（答えを返さない）・fail（接続できない）・conflict（ほかの
#                                                画面で未送信のレビューが作られた状況）・resolve-fail（解決だけ失敗）
#   scripts/preview-editor-rows.sh --pr-list [ファイルの数] [秒数]
#                                              → fixture の PR の、先頭に概要の絵の区画を置いた一覧（ファイルの数は既定 50。
#                                                足りない分はどれも同じ 60 行の本文の偽のファイルを前に足す）を秒数（既定 180）置き、
#                                                人が概要の未解決のスレッドの場所か「表示」を押して、一覧のままスレッドへ
#                                                なめらかに送る動きと強調の出方と消え方を見る。左の列で確認済みを付け外し
#                                                して、区画の畳みが追従するのを見る
#   scripts/preview-editor-rows.sh --stack [秒数] → 絵の区画、見出しを持つ面（編集できる面と読むだけの面）の区画、空きの
#                                                 区画、左右の面の区画を積んだ面の並びを秒数（既定 180）置き、人が並び全体の
#                                                 スクロール・見出しの上端への留まり・押した面への打鍵・日本語の候補窓・境の
#                                                 ドラッグを触り、窓の下の「空きを面に替える」「区画を畳む（見出しだけにする）」
#                                                 「左の幅を替える」で区画の列と配置を置き直す
#   scripts/preview-editor-rows.sh --stack-synthetic
#                                              → 同じ並びの窓へ、マウスのホイールとトラックパッドのドラッグとはじき・押下・
#                                                打鍵を窓の配りに通して流し、並びが動くか・押した面がキーの行き先になるか・
#                                                打鍵がその面の文書に届くかを確かめる
#   scripts/preview-editor-rows.sh --synthetic  → 合成のはじき（6000pt/s）と端の弾みを流しながら、窓が画面に出したコマを
#                                                 受けて（ScreenCaptureKit。画面収録の許可が要る）スレッドの枠線と上下の行の
#                                                 距離がどのコマでも同じかを確かめ、連番の PNG と並べた 1 枚を
#                                                 .preview/flows/rows-trial/ に書き出す
set -euo pipefail
cd "$(dirname "$0")/.."

mode=interactive
seconds=180
case "${1:-}" in
  --synthetic) mode=synthetic ;;
  --side)
    mode=side
    seconds="${2:-$seconds}"
    ;;
  --pr)
    mode=pr
    export ORBE_EDITOR_ROWS_WRITES="${2:-succeed}"
    seconds="${3:-$seconds}"
    ;;
  --pr-list)
    mode=pr-list
    export ORBE_EDITOR_ROWS_FILES="${2:-50}"
    seconds="${3:-$seconds}"
    ;;
  --list)
    mode=list
    seconds="${2:-$seconds}"
    ;;
  --stack)
    mode=stack
    seconds="${2:-$seconds}"
    ;;
  --stack-synthetic) mode=stack-synthetic ;;
  --side-synthetic)
    mode=side-synthetic
    export ORBE_EDITOR_ROWS_SCREEN="${2:-}"
    ;;
  "") ;;
  *) seconds="$1" ;;
esac

ORBE_EDITOR_ROWS_TRIAL=1 ORBE_EDITOR_ROWS_MODE="$mode" ORBE_EDITOR_ROWS_SECONDS="$seconds" \
  swift test --filter "OrbeTests.EditorRowsTrialTests" 2>&1 \
  | grep -E "rows-trial|passed|failed|error:" || true
