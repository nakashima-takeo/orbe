import OrbeTerminalCore
import OrbeTerminalHost
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HostConnectionTests {
  private struct Image {
    let name: String
    let keys: String
    let medium: String
    let path: String
  }

  func testAnImageTheHostReadsReachesTheScreenWithItsContents() throws {
    let folder = TestScratch.caseDir
    TestEnvironment.set(["TMPDIR": folder.path + "/"])
    let host = try startTerminalHost()
    let probe = try TerminalProbe(named: "host")
    let peer = try host.peer()
    peer.send(.launch(.sh("exec \(probe.command)"), as: host.newID()))
    try probe.waitUntilReady()
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    pumpMain(until: { peer.messages.contains(.screenEnd) }, "画面が届く")
    func file(_ name: String, holding contents: Data) throws -> String {
      let file = folder.appendingPathComponent(name)
      try contents.write(to: file)
      return file.path
    }
    let pixel = Data(count: 3)
    let onePixel = "f=24,s=1,v=1"
    let side = 600
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
      ))
    let images = [
      Image(name: "ファイル", keys: onePixel, medium: "f", path: try file("image", holding: pixel)),
      Image(
        name: "一時ファイル", keys: onePixel, medium: "t",
        path: try file("tty-graphics-protocol-image", holding: pixel)),
      Image(name: "共有メモリ", keys: onePixel, medium: "s", path: try sharedMemory(holding: pixel)),
      Image(
        name: "大きなファイル", keys: "f=24,s=\(side),v=\(side)", medium: "f",
        path: try file("large", holding: Data(count: side * side * 3))),
      Image(
        name: "PNG のファイル", keys: "f=100", medium: "f", path: try file("png", holding: png)),
      Image(name: "PNG の共有メモリ", keys: "f=100", medium: "s", path: try sharedMemory(holding: png)),
    ]

    for (id, image) in zip(31..., images) {
      let answer = try probe.ask(command(for: image, id: id), typing: peer.type)

      XCTAssertEqual(answer.reply, "\u{1b}_Gi=\(id);OK\u{1b}\\\u{1b}[0n", image.name)
      pumpMain(
        until: { (try? isShown(id, by: peer)) == true }, "\(image.name): 画面側で表示できる")
    }

    let missing = Image(
      name: "無いファイル", keys: onePixel, medium: "f", path: folder.path + "/missing")
    let answer = try probe.ask(command(for: missing, id: 31), typing: peer.type)
    let display = try probe.ask(display(31), typing: peer.type)
    XCTAssertFalse(answer.reply.contains("OK"), answer.reply)
    XCTAssertFalse(display.reply.contains("OK"), "前提: 読み込みに失敗した画像は、同じ番号の古い画像も消す")
    pumpMain(until: { (try? isShown(31, by: peer)) == false }, "画面側でも古い画像を消す")
  }

  private func command(for image: Image, id: Int) -> String {
    let path = Data(image.path.utf8).base64EncodedString()
    return "\u{1b}_Ga=t,\(image.keys),i=\(id),t=\(image.medium);\(path)\u{1b}\\"
  }

  private func display(_ id: Int) -> String { "\u{1b}_Ga=p,i=\(id)\u{1b}\\" }

  private func isShown(_ id: Int, by peer: HostPeer) throws -> Bool {
    let screen = try PtyOwnerTerminal(
      columns: HostedShell.size.columns, rows: HostedShell.size.rows)
    screen.process(peer.text + display(id))
    return screen.written?.hasSuffix("\u{1b}_Gi=\(id);OK\u{1b}\\") == true
  }
}

extension OrbeTestCase {
  func sharedMemory(holding contents: Data) throws -> String {
    let name = "/orbe-\(UUID().uuidString.prefix(8))"
    let creator = try host(
      .python(
        """
        import _posixshmem, base64, mmap, os, sys
        name, contents = sys.argv[1], base64.b64decode(sys.argv[2])
        memory = _posixshmem.shm_open(name, os.O_CREAT | os.O_RDWR, mode=0o600)
        os.ftruncate(memory, len(contents))
        mmap.mmap(memory, len(contents))[:] = contents
        print("created")
        """, name, contents.base64EncodedString()))
    addTeardownBlock { shm_unlink(name) }
    creator.waitForText("created")
    return name
  }
}
