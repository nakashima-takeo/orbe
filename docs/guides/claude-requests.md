---
title: claude の確認に答えるフックの確かめ方
description: claude の版が上がったときに、登録したデバイスと Mac の画面のどちらからも確認に答えられるかを確かめる手順
updated: 2027-01-01
---

# claude の確認に答えるフックの確かめ方

端末のタブの claude が出す質問・許可・計画の承認には、[待つフック](../spec/agent/claude-requests.md)を通して、登録したデバイスから答えられる。このフックは、claude の公式文書に無い動きにも頼っている。spec に書いた、確かめた版を替えるときは、次の手順で確かめ直す。

## 期待する結果

1. フックが待っている間も、Mac の画面に確認が出ていて、答えられる。
2. Mac で許可すると、端末への通知が `blocked` から変わり、一覧の行が消える。
3. 「中断」で答えると、質問と計画のターンが止まり、続けて次の指示を送れる。
4. 質問の答えと、計画の承認 2 種が効く。「承認（編集は自動で許可）」の後は編集の確認が出ず、「承認（編集ごとに確認）」の後は編集のたびに出る。
5. フックに渡る `CLAUDE_CODE_ENTRYPOINT` が `cli`、背景セッションでは `CLAUDE_CODE_SESSION_ATTENDED` が `0`。背景セッションでも、フックが待つ間に確認が出る。対話の claude の中から起動した `claude -p` では `cli` にならず、フックは待たずに終わる。
6. 確認が 2 つ同時に出ているとき、Mac で 1 つ目に答えると、1 つ目の行だけが消える。どの確認が終わったかは、端末への通知の文言で見分けている。
7. 編集を自動で許可する答えの `description` が、claude の `acceptEdits` モードで確認なしになる範囲と合っている（確かめた版では、`mv` に確認が出る）。公式文書の permission-modes と、前に確かめた版からの changelog の両方を見る（permission-modes の更新が遅れることがある）。

1 が崩れると、フックが待つ間、Mac の利用者も claude を進められない。ほかの項目より先に確かめ、崩れていたら、フックの定義を外すまで配布しない。

## 手順

確かめるビルドを、[sandbox-run](../../.claude/skills/sandbox-run/SKILL.md) の承認モードで起動する。隔離した Orbe はプラグインを登録しないので、フックの定義は claude の起動引数で渡す。

1. 設定の「デバイスを登録」で、デバイスを 1 つ登録する。登録が無いと、フックは待たずに終わる。
2. タブで、確かめるビルドのプラグインを指定して claude を起動する。auto モードでは確認が出ないことがあり、`web-fetch` サブエージェントの確認ではフックが待たないので、どちらも使わない設定で起動する。

   ```bash
   claude --permission-mode default --disallowedTools "Agent(web-fetch)" \
     --plugin-dir "$(dirname "$ORBE_REPORT_BIN")"/../agent-plugin/plugins/*
   ```

3. コマンドの許可・質問・計画を 1 回ずつ出させる。別の端末で一覧と中身を見て、Mac の画面で答える。行が消え、フックのプロセス（`pgrep -fl orbe-request`）が残らないことを確かめる。2 つの URL（例: `https://example.com` と `https://example.org`。公式文書などの、事前に許可されたドメインでは確認が出ない）を同時に取得させて、確認を 2 つ並べた場合も見る（コマンドの許可は 1 つずつ出るので、並ばない）。

   ```bash
   ./scripts/sandbox-run.sh rpc <state_dir> watch_state '{}'
   ./scripts/sandbox-run.sh rpc <state_dir> get_request '{"requestId":"<ID>"}'
   ```

4. もう一度 3 種類を出させ、デバイスから答える。質問と計画では「中断」も試す。
5. 確認が出ている間に、`start` が出力した `pid` へ `kill -9` を送り、`./scripts/sandbox-run.sh reopen <state_dir>` で開き直す。同じ ID の行が残り、`answerable` が `true` に戻ることを確かめる。
6. claude の入力欄で `/bg` を実行して会話を背景へ移し、コマンドの許可を出させる。`claude attach` で開いた画面に、確認が出ていて答えられることを確かめる。`claude --bg` で始めた会話でも、端末をつながないまま確認を出させ、30 秒待ってから開いて、同じことを確かめる。終わったら、背景セッションを `claude stop` で止める。
7. tmux の中で、手順 2 の claude を起動してコマンドの許可を出させ、フックが待つ間も、画面に確認が出ていて答えられることを確かめる。
8. 手順 2 の claude に、同じ `--plugin-dir` を付けた `claude -p` を起動させ、許可の要るコマンドを実行させる。`claude -p` の起動を許可した後は一覧に行が増えず、`claude -p` がデバイスの答えを待たずに終わることを確かめる。
