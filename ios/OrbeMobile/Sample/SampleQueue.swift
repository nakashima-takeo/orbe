import Foundation

extension SampleData {
  static let rendererPrompt = "renderer のテストを増やして。まず、全角と半角が混ざる行から始めてください。"
  static let nextInstructions = [
    "テストが通ったら、README の英語版も更新してください。",
    "最後に、実行時間の長いテストを 5 件挙げて、それぞれ短くできるかを調べてください。分割できるものは、分割の案も出してください。",
    "変更した内容を CHANGELOG に追記してください。",
    "絵文字を含む行のテストも追加してください。",
    "CI の実行時間が延びていないかを確認してください。",
    "使われなくなったテスト用のデータを削除してください。",
    "テストの名前を、確かめている動作が分かる形にそろえてください。",
    "警告が出ている箇所を直してください。",
    "変更を 3 つのコミットに分けてください。",
    "PR を作成し、変更の要点を説明に書いてください。",
  ]
  static let docsInstruction = "終わったら、docs の表も最新の実装に合わせてください。"

  mutating func queue(_ texts: [String], in tab: TabRef) {
    change(tab) { row in
      row.queued = texts.map { Mac.QueuedInstruction(id: UUID(), text: $0) }
    }
  }

  mutating func continueRenderer(queuing count: Int) {
    conversations[Self.rendererTab] = Conversation(Self.rendererPrompt)
    queue(Array(Self.nextInstructions.prefix(count)), in: Self.rendererTab)
  }

  mutating func sendQueuedInRenderer(leaving texts: [String]) {
    conversations[Self.rendererTab] = Conversation(
      Self.nextInstructions[0], response: SampleTexts.mixedWidthResponse, answersPrompt: false)
    queue(texts, in: Self.rendererTab)
  }

  mutating func finishRenderer(queuing count: Int) {
    continueRenderer(queuing: count)
    conversations[Self.rendererTab]?.response = Conversation.Response(
      text: Excerpt(text: SampleTexts.rendererResponse), answersPrompt: true)
    change(Self.rendererTab) { row in
      row.activity?.state = .done(message: nil)
      row.acceptsInstruction = true
    }
  }

  private mutating func change(_ tab: TabRef, _ change: (inout Mac.Tab) -> Void) {
    guard let mac = macs.firstIndex(where: { $0.id == tab.mac }),
      var contents = macs[mac].contents,
      let row = contents.tabs.firstIndex(where: { $0.id == tab.id })
    else { return }
    change(&contents.tabs[row])
    macs[mac].contents = contents
  }
}

extension SampleTexts {
  static let mixedWidthResponse = """
    全角と半角が混ざる行のテストを 6 件追加し、すべて通りました。

    結合文字のテストで、幅の計算が 1 つずれる不具合を見つけたので、あわせて直しました。原因は、濁点を 1 文字として数えていたことです。
    """

  static let rendererResponse = """
    全角と半角が混ざる行のテストを 6 件追加しました。

    - 混在行の折り返し: 行末の全角文字が次の行へ送られることを確認
    - 結合文字: 濁点を分けて書いた文字の幅を確認
    - 絵文字: 肌の色を変えた文字の幅を確認
    - 選択範囲: 全角文字の途中から選んだときの範囲を確認
    - カーソル: 全角文字の上で移動したときの位置を確認
    - 消去: 全角文字の左半分だけを消したときの表示を確認

    結合文字のテストで、幅の計算が 1 つずれる不具合を見つけました。原因は、濁点を 1 文字として数えていたことです。直し方は 2 つあります。

    - 濁点を、前の文字と組み合わせてから、幅を数える
    - 濁点の幅を 0 として数える

    描画の処理を変えずに済む、1 つ目の方法で直しています。修正の途中で、利用上限に達しました。
    """
}
