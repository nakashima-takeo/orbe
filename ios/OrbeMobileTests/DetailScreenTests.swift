import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

@MainActor struct DetailScreenTests {
  let link: FakeLink
  let macs: RemoteMacs
  let state: AppState
  let tab: TabRef

  init() throws {
    link = FakeLink(.sample(), tabs: [.row("working")])
    link.canQueueInstructions = true
    macs = try .connected(to: link)
    state = AppState(macs: macs)
    tab = TabRef(mac: link.mac.id, id: 1)
    state.open(.detail(.tab(tab)))
  }

  private func read(_ row: RemoteState.Tab, answersPrompt: Bool = false) async {
    link.replace([row])
    link.conversations = [
      .success(
        RemoteConversation(
          prompt: .init(text: "続けて", truncated: false),
          response: .init(
            text: String(repeating: "応答の段落。\n\n", count: 80), truncated: false,
            answersPrompt: answersPrompt)))
    ]
    await macs.read(.conversation(tab))
  }

  @Test("会話を読み直しても、1 往復が同じなら、読んでいる位置を動かさず、応答が無いまま止まるか、応答が届くと、先頭から出す")
  func position() async throws {
    await read(.row("working"))
    let screen = await ShownScreen(.tab(tab), in: state)
    func offset(after row: RemoteState.Tab, answersPrompt: Bool = false) async throws -> CGFloat {
      try #require(screen.content).contentOffset.y = 300
      await read(row, answersPrompt: answersPrompt)
      await screen.update()
      return try #require(screen.content).contentOffset.y
    }
    #expect(try await offset(after: .row("working", at: 1)) == 300)
    #expect(try await offset(after: .row("done", at: 2, message: "API のエラーで停止しました。")) == 0)
    #expect(try await offset(after: .row("done", at: 3), answersPrompt: true) == 0)
  }

  @Test("文を入力している間に、許可が届いても、ターンが完了しても、入力欄を作り直さず、キーボードを閉じさせない")
  func keepsInput() async throws {
    await read(.row("working"))
    let screen = await ShownScreen(.tab(tab), in: state)
    let input = try #require(screen.input)
    state.startWriting(in: tab)
    link.contents["a"] = RemoteRequestContent(
      requestId: "a", permissionTitle: "Bash", materials: [], omittedMaterials: 0, choices: [])
    link.state = RemoteState(
      workspaces: [.sample], tabs: [.row("waiting", at: 1)], requests: [.permission("a")])
    await macs.read(.request(RequestRef(mac: tab.mac, id: "a")))
    await screen.update()
    #expect(state.instructionInput?.canChooseAnswer == true)
    #expect(screen.input === input)
    link.state = RemoteState(workspaces: [.sample], tabs: [.row("done", at: 2)], requests: [])
    await read(.row("done", at: 2), answersPrompt: true)
    await screen.update()
    #expect(state.instructionInput?.isQueued == false)
    #expect(screen.input === input)
  }
}
