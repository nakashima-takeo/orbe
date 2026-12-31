import Foundation
import OrbeTerminalWire
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  private func delivered(_ items: (HarnessDeliveryKind, String)...) -> HarnessEntry {
    .delivered(items: items.map { HarnessDeliveredItem(kind: $0, summary: "", shown: $1) })
  }

  private var completed: HarnessEntry {
    .outcome(.completed(waits: [], reportedTo: nil, held: false))
  }

  private var tool: HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: "t", title: "make", kind: "execute", status: .completed, content: [], output: "ok"))
  }

  private func check(
    _ name: String, _ entries: [HarnessEntry], prompt: String?, response: String?,
    answers: Bool = false, in store: HarnessConversationStore
  ) throws {
    let id = seedConversation(in: store, entries: entries)
    let exchange = try store.lastExchange(of: XCTUnwrap(UUID(uuidString: id)))
    XCTAssertEqual(exchange.prompt, prompt.flatMap { Passage($0) }, name)
    XCTAssertEqual(exchange.response, response.flatMap { Passage($0) }, name)
    XCTAssertEqual(exchange.relation == .answer, answers, name)
  }

  func testTheLastExchangeOfAConversationIsFoundInItsEntries() throws {
    let store = openStore()
    defer { store.close() }
    let answered = [
      delivered((.human, "# 直して\n\t`a`")), .message(text: "調べます"), .thought(text: "考え"), tool,
      .toolContent(id: "t", title: "make", content: []), .message(text: "| a |\n"),
      .message(text: "|---|"), completed,
    ]
    let (prompt, response) = ("# 直して\n\t`a`", "| a |\n|---|")

    try check("最後の発言", answered, prompt: prompt, response: response, answers: true, in: store)
    try check(
      "道具だけで終わった", [delivered((.human, "a")), .message(text: "始めます"), tool, completed],
      prompt: "a", response: "始めます", answers: true, in: store)
    try check(
      "次の指示が動いている", answered + [delivered((.human, "次")), .message(text: "途中")],
      prompt: "次", response: response, in: store)
    try check(
      "次の指示を中断した",
      answered + [
        delivered((.human, "次")), .message(text: "途中"), .outcome(.cancelled(cause: .interrupt)),
      ],
      prompt: "次", response: response, in: store)
    try check(
      "次の指示が失敗した",
      answered + [
        delivered((.human, "次")), .message(text: "途中"), .outcome(.failed(reason: "上限", waits: [])),
      ], prompt: "次", response: response, in: store)
    try check(
      "子の報告に続けて答えた",
      answered + [delivered((.childDone, "子の結果")), .message(text: "まとめ"), completed],
      prompt: prompt, response: "まとめ", answers: true, in: store)
    try check(
      "スキルの起動",
      [delivered((.notice, "知らせ"), (.skill, "/review a")), .message(text: "済み"), completed],
      prompt: "/review a", response: "済み", answers: true, in: store)
    try check(
      "発言の無い完了", answered + [delivered((.human, "次")), completed],
      prompt: "次", response: response, in: store)
    try check(
      "指示が無い", [delivered((.childDone, "子")), .message(text: "済み"), completed],
      prompt: nil, response: "済み", in: store)
  }

  func testAPromptSentIntoARunningTurnIsTheLastPrompt() throws {
    let store = openStore()
    defer { store.close() }
    let steered = [
      delivered((.human, "前")), .message(text: "前の答え"), completed,
      delivered((.human, "始め")), .message(text: "途中"), delivered((.human, "割り込み")),
    ]

    try check(
      "割り込みの後に答えて完了した", steered + [.message(text: "答え"), completed],
      prompt: "割り込み", response: "答え", answers: true, in: store)
    try check(
      "割り込んだターンが動いている", steered + [.message(text: "続き")],
      prompt: "割り込み", response: "前の答え", in: store)
  }

  func testAConversationThatHasNotSpokenHasNoExchange() throws {
    let store = openStore()

    XCTAssertEqual(try store.lastExchange(of: UUID()), LastExchange())

    store.close()
    XCTAssertThrowsError(try store.lastExchange(of: UUID()))
  }

  func testAChildSessionIsNotReadAsTheConversation() throws {
    let store = openStore()
    defer { store.close() }
    let id = seedConversation(
      in: store, entries: [delivered((.human, "a")), .message(text: "親"), completed],
      children: [
        makeChildItem(entries: [delivered((.human, "子へ")), .message(text: "子"), completed])
      ])

    let exchange = try store.lastExchange(of: XCTUnwrap(UUID(uuidString: id)))

    XCTAssertEqual([exchange.prompt, exchange.response], [Passage("a"), Passage("親")])
  }
}
