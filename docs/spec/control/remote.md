---
title: ほかのデバイスからの接続
description: Tailscale IPv6 経由のデバイス登録・公開鍵相互認証・許可動詞・異版互換契約
updated: 2027-01-01
---

# ほかのデバイスからの接続

Mac の設定で登録した iPhone 等のデバイスから、Tailscale 経由で workspace・タブ状態、端末文字、エージェントへの直前の指示と最後の応答を読み、[新しい会話を始め](start.md)、[エージェントに次の指示を送り、見た完了を既読にし](instruct.md)、[質問・許可・計画の承認](requests.md)に答える TCP 制御口（[api](api.md) 同一処理、許可動詞のみ分離）。通信型と認証計算は独立パッケージ `Packages/OrbeRemoteWire`（Foundation・CryptoKit）が正本で、アプリ側が Orbe 本体の依存を取得せずに共有できる。

## 待ち受けと安全境界

- **待ち受け 3 条件**: 設定（[settings](../palette/settings.md)）の「接続を受け付ける」オン（既定オフ）・登録済みデバイスまたは期限内登録情報の存在・VPN インターフェース上の Tailscale IPv6（`fd7a:115c:a1e0::/48`）の存在がすべて揃う間だけ TCP 待ち受けし、欠けたら全接続を切断する（接続元も同範囲必須。IPv4 不使用）。開始はタブ照合後、終了時は `control.sock` より先に停止する。
- **ポートと権限**: 初回待ち受けで空きポートを固定し以後は不変。登録・解除・オン/オフは Mac の設定画面専用とし制御 API・`orb`・MCP からの改変を禁じる（デバイスの自己解除 `unregister` のみ例外）。登録デバイスは Mac で任意コマンド実行相当の権限を持つとみなし権限分割しない。
- **解除とオフはすぐに効く**: 登録の解除も「接続を受け付ける」のオフも、保存の成否に依らず、すぐに接続を切る。保存に失敗しても、なくしたデバイスをつながったまま残さないため。保存できなかったことは設定画面に示し、次の保存と終了のときに、もう一度試みる（保存できないまま開き直すと、最後に保存した状態に戻る）。デバイスの要求は、実行の直前に登録と受け付けを確かめ、解除やオフと同時に届いたものは実行しない。認証済みの接続は応答せずに切るので、デバイスからは、届いたか分からない要求になる。解除やオフの前に受け付けた指示と会話の開始は、取り消さない。

## 登録と接続ごとの相互認証

- **鍵分離**: Mac・デバイスとも P-256 鍵ペアを生成し公開鍵のみ交換する（Mac 側はデバイス公開鍵のみ保存し、保存ファイル読取からのなりすましを防ぐ）。Mac ID はハードウェア UUID と state dir 位置から算出（元 UUID 非露出）。
- **登録情報と `register`**: 1 回限り・5 分期限（時計変更・スリープで延長せず、画面閉鎖・登録完了・再生成・オフ・終了で無効）の `orbe-register:1:<base64url JSON>`（QR・テキスト同一）。`register` は合言葉の HMAC-SHA256 証明（ドメインタグ・Mac ID・双方公開鍵・名前）を検証し、応答未達時の同一 `deviceKey` 再送は保存済み登録で冪等成功させる。
- **相互認証（`hello` → `authenticate`）**: 接続ごとに双方が 32B nonce を出し、Mac 先行・デバイス後続の P-256 ECDSA（r‖s 64B）でドメインタグ・Mac ID・双方公開鍵・接続先 IPv6・双方 nonce を署名検証する（反射・中継攻撃防止）。`authenticate` 応答で許可動詞一覧 `verbs` を返す。

## 許可動詞・エラー・アプリ側責務

- **許可動詞と `unregister`**: デバイス許可は接続相手別の明示表で限定する（`list_workspaces`・`list_tabs`・`get_tab_text`・[`read_conversation`](../agent/last-exchange.md)・[`watch_state`](state.md)・[`list_start_options`・`list_start_sources`・`start_conversation`](start.md)・[`get_start`・`cancel_start`・`dismiss_start`](starts.md)・[`send_instruction`・`cancel_instruction`・`mark_read`](instruct.md)・[`get_request`・`answer_request`](requests.md)・[`register_push`](push.md)・`unregister`。起動コマンドに秘密情報を含みうる `list_agents` は除外）。デバイス専用動詞は公開鍵必須型で `control.sock` へ混入させず、`unregister` は自分の登録だけを解除し、応答してから、そのデバイスの接続をすべて切る（`-32000` の応答は、解除は効いたが保存できていないことを表す。保存できないまま Orbe を開き直すと登録が戻るので、デバイスは、解除を確かめられなかったときと同じ案内を出す）。デバイスは、ほかの要求の応答を受け取り終えてから `unregister` を送り（先に送ると、指示などの結果を取りこぼすため。`start_conversation` だけは、待たなくても会話が続く）、その後は何も送らない。
- **追加エラー**: `-32010` 未認証 / `-32011` 未登録または署名不一致 / `-32012` 登録情報期限切れ・取消 / `-32013` 別デバイス登録済み。
- **アプリ側契約**: 自端末も `fd7a:115c:a1e0::/48` 保有を検証してから接続する。`-32011` 受信で鍵を自動削除しない（偽応答対策）。生存確認はアプリ側で行い、未知フィールドは無視する。

## 異版互換契約（公開後変更禁止）

- `register` / `hello` / `authenticate` の引数は変更・追加不可（応答のみ追加可）。認証後動詞と [`state_changed`](state.md) は追加専用（`OrbeRemoteWire` と `remote-access.json` の追加項目は欠落許容）。
- 証明・署名の対象バイト列と Mac ID 計算は不変。登録情報の非互換変更は形式番号を上げる。保存先は [persistence](../platform/persistence.md) の `remote-access.json`。
- iPhone でハーネスの会話を開始する場合や、開始結果・初回接続失敗の詳細・通知を確認する場合は、プッシュ通知の設定にかかわらず、Mac 版と [iPhone アプリ](../../guides/iphone.md#2-アプリをインストールする)の両方の更新が必要。信頼確認で停止したときは、一覧の `done` が未読の失敗を、開始結果の `not_started` が最初の指示の未送信を示す。
