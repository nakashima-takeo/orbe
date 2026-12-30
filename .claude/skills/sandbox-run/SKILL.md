---
name: sandbox-run
description: Orbe の新ビルドを、本物の Orbe を止めずに「隔離した使い捨てインスタンス」として起こし、動作を確かめて必ず片付ける。ship の実機確認から呼ばれるほか、手元の変更を本物を止めず試したい時、自動化スキルが制御 API で無人駆動したい時に使う。「実機確認」「隔離インスタンスで動作確認」「使い捨てで試す」などの時に使う。
---

# sandbox-run — 隔離した使い捨て Orbe で動作を確かめる

Orbe の新ビルドを、本物の Orbe（常用の workspaces・control.sock・フォルダへのアクセスの許可などの OS 側の設定）に**一切触れず**、隔離した使い捨てインスタンスとして起動して動作を確かめる。claude 自身が検証対象の Orbe 内で動いていても、**本物を止めずに新ビルドを検証できる**のが要。起こす・叩く・片付けるの実体は `scripts/sandbox-run.sh` が持つ（state の隔離、親 Orbe が注入した環境の除去、別のアプリとしてのコピーと起動、control.sock の待機、煙探知、片付け）。

二モードで使う（呼び出し目的で排他分岐）:
- **承認モード（既定）**: 人間が触って承認する。ship の実機確認、手元の変更を試したい時。
- **無人モード**: 承認ゲートを飛ばし、隔離インスタンスを制御 API で駆動する。自動化スキル（機械検証の Agent 等）向け。

## 常時効くレンズ（全モード共通）

- **隔離インスタンスへの操作は `scripts/sandbox-run.sh rpc` だけで行う。** 手元の Orbe MCP ツール（`mcp__orbe__*`）と `orb` CLI は**常用インスタンス**に繋がる。使うと利用者の実タブに目印が打ち込まれたうえ、起こしたバンドルについて何も測らないまま緑になる。
- **DMG から起こすときはマウント先を指定する**（`hdiutil attach <dmg> -mountpoint <dir> -nobrowse`）。自動命名は同名ボリュームが既にあると `/Volumes/Orbe 1` へ逃げるので、古い DMG が張りっぱなしのとき別バージョンを起こす。
- **隔離インスタンスは「Orbe Sandbox」という別のアプリとして動く。** 起動するのは、渡された `.app` の bundle ID を `dev.orbe.app.sandbox` に差し替えたコピー。中の端末ホストも `dev.orbe.app.sandbox.terminal-host`（「Orbe Sandbox Terminal Host」）に差し替える。フォルダなどへのアクセスの許可を問う画面は「Orbe Sandbox」の名前で出て、答えても常用の Orbe の設定は変わらない。UserDefaults は隔離インスタンスどうしで共有する。アクセスの許可は、OS がコピーの署名とも照合する。`Orbe.app` 側の署名は、Info.plist に state dir を書くので `start` のたびに変わり、同じビルドでも許可は次の `start` に引き継がれず、許可の画面がもう一度出ることがある。端末ホストの署名は、同じビルドなら変わらない。UserDefaults もアクセスの許可の記録も片付けた後に残るので、初回の許可の画面を確かめる目的には使えない。
- **隔離はコピーに付いている。** 人が終了して開き直しても、`swap` で入れ替えても、同じ state dir で隔離されて起動し、そこから起動したプロセスも含めて、期限と `stop` の対象になる。期限は、最初の `start` のときのまま。
- **使い捨ては必ず片付ける。** 承認・NG・失敗のいずれで終わっても `stop` を通す。片付けが走らなくても、起動から 60 分（`start` が出す `expires_at`）で自動的に消えるが、それは保険であって手順ではない。
- **隔離インスタンスはエージェントプラグインを各 CLI へ登録しない。** 実体化も登録（と登録のためのオンボーディング）もしない——登録は利用者の claude / codex / agy の設定を書き換えるため。隔離インスタンスのタブの agent は、常用の Orbe が登録したプラグイン（hook・MCP のシム）で動き、シムが呼ぶ `orbe-report` / `orbe-mcp` は検証ビルドのもの。プラグインの中身（`app/agent-plugin/`）の変更は、隔離インスタンスでは agent に届かない。

## 手順

```mermaid
flowchart TD
    A[1. 起こす対象を決める] --> B[2. start で隔離起動と煙探知]
    B --> M{モード}
    M -->|承認 既定| C[3a. 触りどころ・build-id・消える時刻を提示<br/>AskUserQuestion で承認]
    M -->|無人| D[3b. rpc で制御 API を駆動]
    C --> E[4. stop で片付け]
    D --> E
```

1. **起こす対象を決める。** 既定は `./scripts/build-app.sh` でビルドした `./build/Orbe.app`（前提不足＝フル Xcode 未導入などでの失敗は出力メッセージ〔`docs/guides/build.md` 参照〕に従う）。呼び出し元が別のバンドルを渡したときはそれを使う（公証済み DMG 内の `Orbe.app` など）。
2. **`./scripts/sandbox-run.sh start [<app>] [--seed <dir>]` を実行する。** state を前もって置きたいとき（`workspaces.json` の見本など）は `--seed` に置き場のディレクトリを渡すと、起こす前にその中身を隔離した state dir へコピーする。隔離起動から煙探知までを通し、`state_dir` / `sock` / `pid` / `build_id` / `expires_at`（自動的に消える時刻）/ `log` を出す。渡した `.app` には書き込まず、state dir の中に作ったコピーを起動する。煙探知は `.app` の起動経路と `AppDelegate` の配線を機械的に確かめる唯一の場所なので、承認モードでも飛ばさない。煙探知は、素のシェルタブを選択せずに起こして行い、終わったら閉じるので、`--seed` で置いた状態（前面の workspace・タブの選択）は復元されたまま見られる。失敗（control.sock が現れない・目印が出ない）したときは自分で片付けて非 0 で返るので、駆動も承認も始めず、失敗として呼び出し側へ返す。
3. モードで分岐:
   - **承認モード（既定）**: 今回の変更が**どこに現れ・何を触って見るか**と、画面 chrome の **build-id が手順2 の `build_id` か**を短く提示する（人間目視が必須の条件があればここで渡す）。`AskUserQuestion` で承認を問い、本文に `expires_at` を「この時刻に自動的に消える」と必ず入れる。返答がその時刻を過ぎていたら、手順2 から起動し直して問い直す。**この承認が後続（確定・マージ等）の許可**。NG・指摘があれば呼び出し側へ差し戻す。
   - **無人モード**: `./scripts/sandbox-run.sh rpc <state_dir> <method> '<params の JSON>' [<timeout 秒>]` で制御 API（`docs/spec/control/api.md`）を駆動して確かめる。`prompt_agent` / `wait_for_event` のように待つメソッドは、その `timeoutMs` より長い timeout 秒を渡す。
   - **開き直した後の動きを確かめるとき（どちらのモードでも）**: インスタンスを終わらせてから、`./scripts/sandbox-run.sh reopen <state_dir>` で、同じ state のまま開き直す。復元と、強制終了の後のつなぎ直しを確かめるのに使う。強制終了は、`start` か前の `reopen` が出した `pid` に `kill -9` を送る。端末ホストとシェルは動き続ける。制御 API の応答を待って、新しい `pid` を出す。まだ動いているインスタンスには使えない。自動的に消える時刻は、`start` が出した `expires_at` のまま変わらない。非 0 で返っても片付けないので、`stop` を通す。
   - **新しい版への入れ替えを確かめるとき（どちらのモードでも）**: `./scripts/sandbox-run.sh swap <state_dir> <新しい.app>` を使う。常用の開発版の入れ替え（`local-release`）と同じ手順で、端末を残したまま入れ替えて開き直し、新しい `pid` と `build_id` を出す。渡した `.app` には書き込まない。隔離インスタンスに終了の確認の画面が出ると、答えるまで待つ。
4. **`./scripts/sandbox-run.sh stop <state_dir>` で片付ける。** 承認・NG・失敗のいずれでも必ず行う。インスタンスと一緒に、コピーの中の端末ホスト（タブのシェルを動かし続ける、Orbe とは別のアプリ）と、どちらかから起動したプロセスもすべて終わる。タブから切り離されたものや、隔離インスタンスの中で最初に起動した共有の常駐プロセス（codex のデーモンなど）も含む。渡すのは `start` が出した `state_dir`。それ以外の中身のあるフォルダを渡すと、消さずに非 0 で返る。非 0 で返ったら片付いていないので、出力（残ったプロセスの pid など）を呼び出し側へ報告する。

## Orbe の契約（このスキルが依存するもの）

- **`ORBE_STATE_DIR`**: 非空ならその直下へ workspaces・control.sock を隔離する（`StateDir` / `OrbePaths`）。全実行体（GUI・`orb` CLI・MCP）が同一解決を共有し、`orb`/`orbe-mcp` は `ORBE_STATE_DIR` 併用時に継承 `ORBE_SOCK` を無視する（隔離インスタンス操作が実 Orbe へ逸れない）。
- **`./scripts/build-app.sh`**: `./build/Orbe.app` を生成し、末尾に build-id を出す。
- **build-id**: `build-app.sh` が git 短縮 SHA を `Info.plist` の `OrbeBuildID` に刻み、chrome（`StatusRowView`）が表示する。**バンドルの同一性を名乗る唯一の値**——バージョン文字列も bundle ID も、版が違っても同じ値を取りうる。
- **control.sock**: `$ORBE_STATE_DIR/control.sock`。隔離インスタンスを制御 API で駆動する口。
