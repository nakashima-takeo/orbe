---
title: 問い合わせ
description: エージェントが答えを待っている質問と許可を、1 つの形で一覧にし、中身を読み、登録したデバイスから答える仕組み。答えの結果と、終わった問い合わせの扱い
updated: 2026-12-31
---

# 問い合わせ

エージェントが利用者の答えを待っているものを、1 件ずつ「問い合わせ」として扱う。質問と、ツールの実行などの許可がある。Mac の前にいなくても、何を聞かれているかを読んで答え、作業を先へ進められるようにするため。

問い合わせが出る場所は 3 つある。どこから出ても、一覧・中身・答え方は同じ形になる。

| 出る場所 | 外から読めるもの | 外から答える |
|---|---|---|
| [ハーネス](../agent/harness.md)のタブの会話 | 一覧と中身 | できる |
| [ジョブ](../platform/jobs.md#確認待ち)の会話 | 一覧と中身 | できる |
| 端末のタブのエージェント | 一覧。中身は agy の質問だけ | できない |

一覧は [`watch_state`](state.md) の `requests` で受け取り、中身は `get_request` で読み、`answer_request` で答える。

**列挙は 1 か所で行い、中身を読むときも答えるときも、対象をそこから探す。** 一覧に出ているものだけに答えられ、答えられるものは必ず一覧に出る。

## 一覧の行

| 鍵 | 中身 |
|---|---|
| `requestId` | 問い合わせの ID。Orbe を開き直しても、同じ ID が別の問い合わせを指すことは無い。ID の文字列の形式に意味は無い |
| `tabId`・`job` | 持ち主。どちらか 1 つだけが付く。`job` は `workspaceId`・`jobId`・`name`・`runId` を持つ |
| `agent` | 問い合わせを出した会話の CLI。子の会話が出したものなら、子の CLI |
| `kind` | `question`（質問）・`permission`（許可）。端末のタブの待ちは、agy の質問を除いて種類が分からないので省く |
| `heading` | 1 行の[見出し](#見出し)。作れなければ省く |
| `raisedAt` | 問い合わせが出た時刻（UTC・ミリ秒） |
| `answerable` | 外から答えられるか |
| `reason` | 答えられない理由。`answerable` が `false` のときだけ付き、値は `mac_only` |

- **ジョブの会話の問い合わせは、持ち主をジョブとする 1 行だけになる。** 会話のタブを開いていても、閉じていても変わらない。`job` は最初に起動したジョブとその実行を指す。`subjob` で呼ばれた実行の問い合わせも、呼んだ側の `job` で載る。
- 待たずに失敗にする[設定](../platform/jobs.md#確認待ち)のジョブの問い合わせは、載せない。
- 端末のタブは、状態が `waiting` の間、1 行を出す。待っている間に文言が変わると、同じ行の見出しが変わる。
- 選べる答えが 1 つも無い許可は、`answerable` が `false` になる。ジョブの会話で、CLI が選択肢を出さないときに起きる。

### 見出し

200 文字までの 1 行。超える分は切り、末尾を「…」にする。

| 問い合わせ | 見出し |
|---|---|
| 質問 | 1 問目の本文。空なら、その問いの短い見出し |
| コマンドの許可 | CLI が付けた題名の、空でない最初の行。ふつうは、コマンドの最初の行になる |
| ファイルを変える許可 | 最初の差分のパス |
| ほかの許可 | CLI が付けた題名 |
| 端末のタブの待ち | タブの行の `message` と同じ文言。agy の質問では、1 問目の本文 |

## 中身を読む

`get_request {requestId}` は、質問か許可の中身と、選べる答えの並び `choices` を返す。待っていない ID は `-32004`。端末のタブの待ちで、agy の質問でないものは、`-32000 "request has no content"`。

質問では、`questions` に、すべての問いが入る。

```json
{"requestId":"…","kind":"question",
 "questions":[{"questionId":"0","header":"方式","question":"どちらの案で進めますか",
   "multiSelect":false,"freeText":true,
   "options":[{"optionId":"0","label":"案 A","description":"…"}]}],
 "choices":[{"optionId":"interrupt","label":"中断","kind":"interrupt"}]}
```

- `freeText` は、文章で答えられるか。端末の agy の質問では `false` で、`choices` も空になる。
- 問いの本文は、改行を残し、8 KiB か 100 行を超える分を切る。選択肢の名前は 1 行にし、説明は改行を残して、どちらも 1,000 文字を超える分を切る。切ったときは、末尾を「…」にする。名前が切れていても、エージェントには名前の全文を渡す。
- 端末の agy の質問は、問いの本文も選択肢の名前も、受け取るときに 1,000 文字で切る。切ったことは示さない。

許可では、題名 `title` と、判断の材料 `materials` が入る。

```json
{"requestId":"…","kind":"permission","title":"swift test",
 "materials":[
   {"kind":"command","text":"swift test","truncated":false},
   {"kind":"text","text":"テストを実行する","truncated":false},
   {"kind":"diff","path":"/…/A.swift","added":2,"removed":1,"truncated":false,
    "rows":[{"kind":"context","text":"…"},{"kind":"removed","text":"…"},{"kind":"added","text":"…"},
            {"kind":"context","text":"…"},{"kind":"context","text":"…"},
            {"kind":"skipped","lines":40},
            {"kind":"context","text":"…"},{"kind":"context","text":"…"},{"kind":"added","text":"…"}]},
   {"kind":"arguments","text":"{…}","truncated":false}],
 "omittedMaterials":0,
 "choices":[{"optionId":"cli:allow","label":"Allow","kind":"allow_once"},
            {"optionId":"interrupt","label":"中断","kind":"interrupt"}]}
```

- **材料は、Mac の[許可の確認カード](../agent/harness-stream.md#確認カード質問許可)と同じもの。** 分け方と上限は、[harness](../agent/harness.md#許可の材料) にある。
- `rows` の `skipped` は、変更と変更の間で省いた、変わっていない行の数。上限を超えて省いた行は、必ず後ろにまとまり、`truncated` だけで示す。長い行と長いパスを途中で切ったときも、`truncated` は `true` になる。
- `added`・`removed` は、行を省く前の数。大きすぎて計算しない差分では、`rows` と一緒に省き、パスだけを渡す。
- 差分に行番号は付けない。変える部分の文だけを渡す CLI があり、付けた番号をファイルの中の行番号と区別できないため。
- `omittedMaterials` は、多すぎて載せなかった材料の数。
- 外部から来た文は、制御文字と見えない文字を、画面と同じ規則で除くか、見える形にしてから渡す。

### 選べる答え

`choices` の `kind` は `allow_once`・`allow_always`・`reject`・`interrupt`・`other`（CLI が、ACP で決まっていない種類を付けたもの）。`label` は、CLI の選択肢では CLI が付けた名前で、Mac のボタンと同じ。`kind` が同じでも、選んだ後の動きは CLI と場面で違うことがあるので、名前を見せて選んでもらう。

「中断」は、Orbe が付ける答え。[会話の一括中断](../agent/harness.md#中断終了再起動復元)と同じで、実行中のターンを子の会話も含めて終わらせ、同じ会話でほかに待っていた問い合わせも終わらせる。まだエージェントに届いていない指示は、入力欄か [Stash](../agent/harness-stream.md#stash) に戻る。ジョブの会話には付けない。止めるには、ジョブを中断する。

## 答える

`answer_request` に、`requestId` と、次のどちらか 1 つを渡す。

- `optionId`: `choices` の 1 つを選ぶ。
- `answers`: すべての問いに、1 回で答える。

```json
{"requestId":"…","optionId":"cli:allow"}
{"requestId":"…","answers":[{"questionId":"0","optionIds":["1"]},
                            {"questionId":"1","optionIds":["0","2"],"text":"ログも残す"}]}
```

単一選択の問いには、選択肢 1 つか `text` のどちらかで答える。複数選択では、合わせて 1 つ以上にする。`text` は、空白だけにできない。合わない答えは `-32602` で、問い合わせは待ったまま残る。

答えは、Mac の画面で答えたときと同じ処理に渡す。会話の履歴に残る文も同じになる。Mac の画面が別の問い合わせに切り替わった直後は、[誤操作ガード](../agent/harness-stream.md#確認カード質問許可)が働くので、前の問い合わせに向けたキーが、次のものに効くことは無い。

**`answer_request` は、[デバイスだけの動詞](remote.md#使える動詞)にする。** `control.sock` からは呼べない。Mac の中で動くエージェントが、ほかの会話の許可に自分で答えられないようにするため。`get_request` は、`control.sock` からも呼べる。

### 結果

| `outcome` | 意味 |
|---|---|
| `accepted` | エージェントに渡した |
| `already_answered` | 先に答えが決まっていた。Mac での答え・中断と、`Allow all` への切り替えによる自動の許可を含む |
| `not_delivered` | 渡していない。`reason` が付く |

| `reason` | いつ |
|---|---|
| `closed` | 会話が閉じた。タブを閉じた、ジョブが止まった、ジョブが会話を引き取った |
| `agent_ended` | エージェントが終わったか、待つのをやめた。子の会話が失敗して止まったときを含む |
| `mac_only` | Mac の画面でだけ答えられる |
| `not_found` | Orbe が知らない ID。前に送った答えが届いていたかどうかは分からない |

**同じデバイスが同じ答えを送り直すと、最初と同じ `accepted` を返し、エージェントには 2 回渡さない。** 応答が届かなかったデバイスが、そのまま送り直せるようにするため。違う答えと、別のデバイスの答えは、`already_answered` になる。

## 終わった問い合わせ

待ちから外れた問い合わせの終わり方と、受け付けた答えを、新しいものから 1,000 件覚えておく。遅れて届いた答えに、何が起きたかを返すため。メモリーの中だけに持つので、Orbe を開き直すと、前の ID はすべて `not_found` になる。

会話をつなぎ直しても、前の問い合わせは戻らない。同じ会話の新しい問い合わせは、別の ID になる。前の ID で送った答えが、新しい問い合わせに渡ることは無い。

既知の制約: ジョブの実行が終わってから、その会話が閉じるまでのごく短い間に届いた答えは、`closed` ではなく `not_found` になることがある。
