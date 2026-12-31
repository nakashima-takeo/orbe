---
title: iPhone アプリを使う
description: iPhone アプリのインストールから Mac の登録・更新・解除までの、利用者の手順
updated: 2027-01-01
---

# iPhone アプリを使う

外出先の iPhone から、Mac の Orbe で動くエージェントに答え、指示を送るための手順。アプリは App Store では配布していない。Mac でビルドし、自分の iPhone にインストールする。

## 必要なもの

- iOS 27 以降の iPhone と、[Xcode 27](build.md#iphone-アプリ) が入った Mac
- Apple Developer Program のメンバーシップ。無料の「Personal Team」では、7 日でアプリを開けなくなる
- Mac と iPhone の両方に [Tailscale](https://tailscale.com/download)

iPhone から答えられるのは、ハーネス・ジョブ・端末の claude の問い合わせ。端末の codex と agy の確認には、Mac で答える。

## 1. 準備する

1. Mac の Orbe を最新の版に更新する。更新の前から動いている claude は、起動し直すか、`/reload-plugins` を実行する。どちらかを行うまで、その claude の確認には iPhone から答えられない。
2. Mac と iPhone の Tailscale に、同じアカウントでサインインする。iPhone では、Tailscale の設定で「VPN On Demand」をオンにする。オンにすると、手動で接続する必要がなくなる。
3. Xcode の「Settings」›「Apple Accounts」でサインインし、チームが「Personal Team」ではないことを確かめる。「Manage Certificates…」で「Apple Development」の証明書を作る。
4. iPhone をケーブルで Mac に接続し、「このコンピュータを信頼」を選ぶ。Xcode の「Open Developer Tool」›「Device Hub」で iPhone を選び、「Pair」が表示されたら押す。ペアリングを始めるまで、次の「デベロッパモード」は表示されない。
5. iPhone の「設定」›「プライバシーとセキュリティ」›「デベロッパモード」をオンにし、再起動する。再起動した後に出る確認でも、オンにすることを選ぶ。

## 2. アプリをインストールする

```bash
scripts/ios-app.sh install                     # 接続した iPhone が 1 台のとき
scripts/ios-app.sh install "<iPhone の名前>"   # 2 台以上のとき
```

証明書のチームが 2 つ以上あるときは、`ORBE_IOS_TEAM=<チーム ID>` を付けて実行する。

最後に表示される期限（通常は 1 年後）を過ぎると、アプリを開けなくなる。期限が切れたときと、アプリを更新するときは、同じコマンドをもう一度実行する。登録した Mac は、そのまま残る。

## 3. Mac を登録する

1. Mac の Orbe で `⌘,` を押し、「ほかのデバイスからの接続」を開く。「接続を受け付ける」をオンにし、「デバイスを登録」を選ぶ。QR コードは 5 分で無効になる。登録が終わるまで、画面を開いておく。
2. iPhone のアプリで「Mac を追加」を選び、QR コードを読み取る。
3. Mac の名前を確かめ、この iPhone の名前を入力して登録する。名前は、Mac の「登録済みのデバイス」に表示される。

2 台目からの Mac は、アプリの「設定」から同じ手順で登録する。

登録した iPhone からは、Mac で任意のコマンドを実行できる。ほかの人が触れることがある iPhone では、ホーム画面でアプリを長押しし、「Face ID を必要にする」を選ぶ。

## 接続できないとき

| 表示 | 確かめること |
|---|---|
| iPhone の Tailscale が接続されていません | iPhone の Tailscale を接続する |
| Mac に接続できません | Mac がスリープしていないか、Orbe が起動しているか、Mac の Tailscale が接続されているか、「接続を受け付ける」がオンか、「登録済みのデバイス」にこの iPhone が残っているか。すべて問題なければ、「Mac を追加」で登録し直す |
| この iPhone の登録がありません | 登録し直す |
| Mac の Orbe を更新してください | Mac の Orbe を最新の版にする |

## 登録を解除する

アプリの「設定」で Mac を選び、登録を解除する。Mac に接続できないまま解除したときは、Mac の「登録済みのデバイス」でも解除する。

アプリで解除できなかったときと、iPhone を手放した・紛失したときは、Mac の「登録済みのデバイス」で解除する。機種を変えたら、新しい iPhone で登録し直し、前の iPhone の登録を Mac で解除する。
