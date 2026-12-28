import OrbeTerminalCore
import OrbeTerminalHost
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HostConnectionTests {
  private struct Image {
    let name: String
    let medium: String
    let path: String
    var side = 1
  }

  func testAnImageTheHostReadsReachesTheScreenWithItsContents() throws {
    let folder = TestScratch.caseDir
    TestEnvironment.set(["TMPDIR": folder.path + "/"])
    let host = try startTerminalHost()
    let probe = try TerminalProbe(named: "host")
    let peer = try host.peer()
    peer.send(.launch(.sh("exec \(probe.command)"), as: host.newID()))
    try probe.waitUntilReady()
    peer.send(.requestScreen(size: nil, encoding: .vt))
    pumpMain(until: { peer.messages.contains(.screenEnd) }, "画面が届く")
    func file(_ name: String, side: Int) throws -> String {
      let file = folder.appendingPathComponent(name)
      try Data(count: side * side * 3).write(to: file)
      return file.path
    }
    let images = [
      Image(name: "ファイル", medium: "f", path: try file("image", side: 1)),
      Image(
        name: "一時ファイル", medium: "t", path: try file("tty-graphics-protocol-image", side: 1)),
      Image(name: "共有メモリ", medium: "s", path: try sharedMemory(holding: 3)),
      Image(name: "大きなファイル", medium: "f", path: try file("large", side: 600), side: 600),
    ]

    for (id, image) in zip(31..., images) {
      let answer = try probe.ask(command(for: image, id: id), typing: peer.type)

      XCTAssertEqual(answer.reply, "\u{1b}_Gi=\(id);OK\u{1b}\\\u{1b}[0n", image.name)
      pumpMain(
        until: { (try? isShown(id, by: peer)) == true }, "\(image.name): 画面側で表示できる")
    }

    let missing = Image(name: "無いファイル", medium: "f", path: folder.path + "/missing")
    let answer = try probe.ask(command(for: missing, id: 31), typing: peer.type)
    let display = try probe.ask(display(31), typing: peer.type)
    XCTAssertFalse(answer.reply.contains("OK"), answer.reply)
    XCTAssertFalse(display.reply.contains("OK"), "前提: 読み込みに失敗した画像は、同じ番号の古い画像も消す")
    pumpMain(until: { (try? isShown(31, by: peer)) == false }, "画面側でも古い画像を消す")
  }
  private func sharedMemory(holding count: Int) throws -> String {
    let name = "/orbe-\(UUID().uuidString.prefix(8))"
    let creator = try host(
      .python(
        """
        import _posixshmem, mmap, os, sys
        name, count = sys.argv[1], int(sys.argv[2])
        memory = _posixshmem.shm_open(name, os.O_CREAT | os.O_RDWR, mode=0o600)
        os.ftruncate(memory, count)
        mmap.mmap(memory, count)[:] = bytes(count)
        print("created")
        """, name, "\(count)"))
    addTeardownBlock { shm_unlink(name) }
    creator.waitForText("created")
    return name
  }

  private func command(for image: Image, id: Int) -> String {
    let path = Data(image.path.utf8).base64EncodedString()
    let keys = "a=t,f=24,s=\(image.side),v=\(image.side),i=\(id),t=\(image.medium)"
    return "\u{1b}_G\(keys);\(path)\u{1b}\\"
  }

  private func display(_ id: Int) -> String { "\u{1b}_Ga=p,i=\(id)\u{1b}\\" }

  private func isShown(_ id: Int, by peer: HostPeer) throws -> Bool {
    let screen = try PtyOwnerTerminal(
      columns: HostedShell.size.columns, rows: HostedShell.size.rows)
    screen.process(peer.text + display(id))
    return screen.written?.hasSuffix("\u{1b}_Gi=\(id);OK\u{1b}\\") == true
  }
}
