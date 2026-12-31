---
name: local-release
description: Orbe をビルドして自分の Mac の /Applications/Orbe Dev.app に最新版として据える（ローカルリリース）。「ローカルに反映」「自分の PC を最新版に」「local-release」や、ship のマージ後に常用の開発版を更新したい時に使う。
---

# local-release — 自分の Mac の Orbe Dev を最新ビルドに入れ替える

開発中の Orbe を、常用の開発版（`/Applications/Orbe Dev.app`）へ最新ビルドとして据えるスキル。**本番の `/Applications/Orbe.app` には触れない**——dev は bundle id `dev.orbe.app.dev` の別アプリとして本番と共存し、state も設定も分かれる。処理の実体は `scripts/install.sh`（release ビルド → 新しい版を隔離して起動確認 → 起動中の Orbe Dev を終了 → 入れ替え → 起動）。このスキルはその呼び出し口。Orbe Dev を開き直しても、タブのシェルと、その中のプログラムは動き続ける。

## いつ使うか
- ship のマージ後、確定した main を常用の開発版に反映する（ship の末尾から呼ばれる）。
- ship を通さず手で直した／`git pull` で取り込んだ後、単体 `/local-release` で反映する。

## 手順
1. このセッションが Orbe Dev のハーネスかジョブで動いているなら、先に「入れ替えると、このセッションも終わる。入れ替えは最後まで進み、経過は `~/Library/Application Support/dev.orbe.app.dev/swap.log` に残る」と伝える。タブのシェルや別のアプリで動いているセッションは続くので、伝えなくてよい。
2. `./scripts/install.sh` を、ツールのバックグラウンド実行で起動する。未保存の文書や、動いているハーネス・ジョブがあると、Orbe Dev に確認の画面が出て、答えるまで待ち続けるため、時間制限のある実行では途中で打ち切られる。待っている間は、確認の画面に答えるよう利用者に伝える。
3. `==> 完了` まで待ち、出力の build-id を短く報告する。失敗で終わったら、出力の案内を利用者に伝える。
   - **ビルド・起動確認・起動確認の後片付けのどれかに失敗したとき**: 常用の Orbe Dev は変わっていない。出力から原因を調べて報告する。
   - **確認が取り消されたとき**: 何も変わっていない。Orbe Dev を強制終了して進めず、入れ替えるかどうかを利用者に任せる。
   - **前提不足（フル Xcode 未導入など）のとき**: 出力されたメッセージ（`docs/guides/build.md` 参照）に従う。
