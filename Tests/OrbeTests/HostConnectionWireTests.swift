import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

final class HostConnectionWireTests: OrbeTestCase {
  private typealias Content = [String: Any]

  private struct Published<Message> {
    let message: Message
    let kind: UInt8
    let payload: Data

    init(_ message: Message, _ kind: UInt8, _ payload: Data = Data()) {
      self.message = message
      self.kind = kind
      self.payload = payload
    }

    init(_ message: Message, _ kind: UInt8, _ json: String) {
      self.init(message, kind, Data(json.utf8))
    }

    var bytes: Data {
      let count = payload.count
      return Data([
        kind, UInt8(count & 0xFF), UInt8(count >> 8 & 0xFF), UInt8(count >> 16 & 0xFF),
        UInt8(count >> 24),
      ]) + payload
    }
  }

  func testMessagesKeepThePublishedForm() throws {
    try assertPublishedForm(of: Self.screenMessages, frames: \.frames, read: ScreenMessage.init)
    try assertPublishedForm(of: Self.hostMessages, frames: \.frames, read: HostMessage.init)
  }

  func testAnUnreadableItemFallsBackWithoutAffectingTheRest() throws {
    let launch = try content(of: Data(Self.launch.utf8))
    let original = try XCTUnwrap(launchMessage(launch))
    var extended = launch
    extended["added"] = ["later": 1]
    XCTAssertEqual(launchMessage(extended), original, "知らない項目")

    for section in ["launchSettings", "settings"] {
      let items = try XCTUnwrap(launch[section] as? Content)
      for name in items.keys {
        var unreadable = launch
        unreadable[section] = items.merging([name: Content()]) { $1 }
        var missing = launch
        missing[section] = items.filter { $0.key != name }

        let message = try XCTUnwrap(launchMessage(unreadable), name)
        XCTAssertEqual(launchMessage(missing), message, "\(name): 読めない場合と、欠けた場合")
        let written = try content(of: Data(message.frames[0].payload))
        let kept = try XCTUnwrap(written[section] as? Content, name)
        let changed = items.keys.filter { !includes(kept[$0], items[$0]) }
        XCTAssertEqual(changed, [name])
      }
    }
    for name in ["workingDirectory", "launchSettings", "settings"] {
      XCTAssertNotNil(launchMessage(launch.filter { $0.key != name }), name)
    }
    for name in ["terminal", "arguments", "environment", "size", "inputLength"] {
      XCTAssertNil(launchMessage(launch.filter { $0.key != name }), name)
    }

    let laterRefusal = Frame(kind: 132, payload: Array(#"{"reason":"later"}"#.utf8))
    XCTAssertEqual(HostMessage(laterRefusal), .refused(.unknown))
    let laterEncoding = Frame(kind: 3, payload: Array(#"{"encoding":"later"}"#.utf8))
    XCTAssertEqual(ScreenMessage(laterEncoding), .requestScreen(size: nil, encoding: .vt))
  }

  func testAnAgentReportKeepsThePublishedFormAndLosesOnlyTheItemsItCannotRead() throws {
    let published = try content(
      of: Data(
        """
        {"terminal":7,"shellId":"shell-1","agent":"claude","state":"waiting","sessionId":"s-1",\
        "message":"続けますか","messageSource":"tool","reason":"logout","reportedAt":1000.5}
        """.utf8))
    let report = AgentHookReport(
      terminal: TerminalID(7), shellId: "shell-1", agent: "claude", state: "waiting",
      sessionId: "s-1", message: "続けますか", messageSource: "tool", reason: "logout",
      reportedAt: Date(timeIntervalSince1970: 1000.5))
    XCTAssertEqual(agentReport(published.merging(["added": ["later": 1]]) { $1 }), report)
    XCTAssertEqual(try content(of: report.bytes) as NSDictionary, published as NSDictionary)

    for name in published.keys {
      let missing = published.filter { $0.key != name }
      for changed in [missing, published.merging([name: Content()]) { $1 }] {
        let read = agentReport(changed)
        if ["terminal", "agent", "state"].contains(name) {
          XCTAssertNil(read, name)
        } else {
          let kept = try content(of: XCTUnwrap(read, name).bytes)
          XCTAssertEqual(kept as NSDictionary, missing as NSDictionary, name)
        }
      }
    }
  }

  private func assertPublishedForm<Message: Equatable>(
    of published: [Published<Message>], frames: (Message) -> [Frame], read: (Frame) -> Message?
  ) throws {
    let received = try receive(published.reduce(into: Data()) { $0 += $1.bytes })
    XCTAssertEqual(received.count, published.count)
    for (item, frame) in zip(published, received) {
      XCTAssertEqual(read(frame), item.message, "種別 \(item.kind) を読む")
    }

    for item in published {
      let written = try send(frames(item.message))
      let payload = Data(written.dropFirst(5))
      let header = Published(item.message, item.kind, payload).bytes.prefix(5)
      XCTAssertEqual(written.prefix(5), header, "種別 \(item.kind) の先頭")
      guard item.payload.first == UInt8(ascii: "{") else {
        XCTAssertEqual(payload, item.payload, "種別 \(item.kind) の中身")
        continue
      }
      XCTAssertTrue(
        includes(try content(of: payload), try content(of: item.payload)),
        "種別 \(item.kind) の中身: \(String(bytes: payload.prefix(1000), encoding: .utf8) ?? "")")
    }
  }

  private func receive(_ bytes: Data) throws -> [Frame] {
    let (near, far) = try connectedSockets()
    let received = LockedBox<[Frame]>([])
    let closed = LockedBox(false)
    let queue = DispatchQueue(label: "dev.orbe.tests.wire")
    let connection = FramedConnection(descriptor: near, receiveQueue: queue, sendQueue: queue)
    connection.begin(
      onFrame: { frame in received.mutate { $0.append(frame) } }, onClose: { closed.set(true) })
    let writer = FileHandle(fileDescriptor: far, closeOnDealloc: true)
    try writer.write(contentsOf: bytes)
    try writer.close()
    pumpMain(until: { closed.get() }, "受け取り終える")
    return received.get()
  }

  private func send(_ frames: [Frame]) throws -> Data {
    let (near, far) = try connectedSockets()
    let queue = DispatchQueue(label: "dev.orbe.tests.wire")
    let connection = FramedConnection(descriptor: near, receiveQueue: queue, sendQueue: queue)
    connection.begin(onFrame: { _ in }, onClose: {})
    connection.send(frames)
    connection.close()
    return try FileHandle(fileDescriptor: far, closeOnDealloc: true).readToEnd() ?? Data()
  }

  private func connectedSockets() throws -> (near: Int32, far: Int32) {
    let path = TestScratch.caseDir.appendingPathComponent("wire.sock").path
    let listener = try UnixSocket.listen(at: path)
    defer {
      close(listener)
      unlink(path)
    }
    let near = try UnixSocket.connect(to: path)
    return (near, try UnixSocket.accept(from: listener))
  }

  private func launchMessage(_ content: Content) -> ScreenMessage? {
    guard let payload = try? JSONSerialization.data(withJSONObject: content) else { return nil }
    return ScreenMessage(Frame(kind: 1, payload: Array(payload)))
  }

  private func agentReport(_ content: Content) -> AgentHookReport? {
    (try? JSONSerialization.data(withJSONObject: content)).flatMap(AgentHookReport.init)
  }

  private func content(of payload: Data) throws -> Content {
    try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? Content)
  }

  private func includes(_ written: Any?, _ published: Any?) -> Bool {
    guard let published = published as? Content else {
      return written as? NSObject == published as? NSObject
    }
    guard let written = written as? Content else { return false }
    return published.allSatisfy { name, value in includes(written[name], value) }
  }
}

extension HostConnectionWireTests {
  private static let size = TerminalSize(columns: 80, rows: 24, cellWidth: 9, cellHeight: 18)
  private static let sizeJSON = #"{"columns":80,"rows":24,"cellWidth":9,"cellHeight":18}"#

  private static let launch = """
    {"terminal":7,"arguments":["L2Jpbi9zaA==","/w=="],"environment":["QT0x"],\
    "workingDirectory":"/usr","size":\(sizeJSON),"launchSettings":{"scrollbackByteLimit":null,\
    "scrollbackLineLimit":1000,"graphemeWidth":"legacy"},\
    "settings":\(settingsJSON("light", "bar", "blinking")),"inputLength":3}
    """

  private static var screenMessages: [Published<ScreenMessage>] {
    let request = LaunchRequest(
      id: TerminalID(7), arguments: [Array("/bin/sh".utf8), [0xFF]],
      environment: [Array("A=1".utf8)], workingDirectory: "/usr", size: size,
      launchSettings: TerminalLaunchSettings(
        scrollbackByteLimit: nil, scrollbackLineLimit: 1000, graphemeWidth: .legacy),
      settings: settings(.light, .bar, .blinking), inputLength: 3)
    return [
      Published(.launch(request), 1, launch),
      Published(.open(TerminalID(7)), 2, #"{"terminal":7}"#),
      Published(
        .requestScreen(size: size, encoding: .snapshot), 3,
        #"{"size":\#(sizeJSON),"encoding":"snapshot"}"#),
      Published(.requestScreen(size: nil, encoding: .vt), 3, #"{"encoding":"vt"}"#),
      Published(.input([0x00, 0xFF]), 4, Data([0x00, 0xFF])),
      Published(.resize(size), 5, sizeJSON),
      Published(
        .apply(settings(.dark, .block, .steady)), 6, settingsJSON("dark", "block", "steady")),
      Published(
        .apply(settings(.dark, .underline, .unset)), 6, settingsJSON("dark", "underline", "unset")),
      Published(
        .apply(settings(.dark, .hollowBlock, .unset)), 6,
        settingsJSON("dark", "hollowBlock", "unset")),
      Published(.setVisible(true), 7, #"{"visible":true}"#),
      Published(.clear, 8), Published(.reset, 9), Published(.stop, 10), Published(.stopHost, 13),
      Published(.swapHost(executable: "/usr/host"), 14, #"{"executable":"/usr/host"}"#),
      Published(.reportsApplied, 17),
    ]
  }

  private static var hostMessages: [Published<HostMessage>] {
    let state = TerminalState(
      title: "題名", workingDirectory: "/usr", isReadingPassword: true, isAtPrompt: false,
      snapshotFollows: true)
    let runtime = Duration.milliseconds(1500)
    return [
      Published(
        .hello(ghosttyCommit: "bbafa6036", executable: "0a1b"), 129,
        #"{"ghosttyCommit":"bbafa6036","executable":"0a1b"}"#),
      Published(.unsupported(kind: 11), 130, #"{"kind":11}"#),
      Published(.attached, 131),
      Published(.refused(.idInUse), 132, #"{"reason":"idInUse"}"#),
      Published(.refused(.terminalNotFound), 132, #"{"reason":"terminalNotFound"}"#),
      Published(
        .refused(.launchFailed(errno: E2BIG)), 132, #"{"reason":"launchFailed","errno":7}"#),
      Published(
        .state(state), 133,
        #"{"title":"題名","workingDirectory":"/usr","passwordInput":true,"snapshotFollows":true}"#),
      Published(.snapshot([0x00, 0xFF]), 134, Data([0x00, 0xFF])),
      Published(.screenEnd, 135),
      Published(.output([0x1B, 0xFF]), 136, Data([0x1B, 0xFF])),
      Published(.title("題名"), 137, #"{"title":"題名"}"#),
      Published(.workingDirectory("/usr"), 138, #"{"workingDirectory":"/usr"}"#),
      Published(.passwordInput(true), 139, #"{"passwordInput":true}"#),
      Published(
        .exited(ShellExit(status: .code(7), runtime: runtime)), 140,
        #"{"code":7,"runtimeNanoseconds":1500000000}"#),
      Published(
        .exited(ShellExit(status: .signal(9), runtime: runtime)), 140,
        #"{"signal":9,"runtimeNanoseconds":1500000000}"#),
      Published(.swapRefused(reason: "理由"), 144, #"{"reason":"理由"}"#),
      Published(
        .reports([Data("{}".utf8), Data([0xFF])]), 146, #"{"reports":["e30=","/w=="]}"#),
    ]
  }

  private static func settings(
    _ scheme: TerminalSettings.ColorScheme, _ cursor: TerminalSettings.CursorStyle,
    _ blink: TerminalSettings.CursorBlink
  ) -> TerminalSettings {
    TerminalSettings(
      colorScheme: scheme, foreground: .init(red: 1, green: 2, blue: 3),
      background: .init(red: 0xAB, green: 0xCD, blue: 0xEF),
      cursorColor: .init(red: 4, green: 5, blue: 6),
      palette: (0..<256).map { .init(red: 7, green: 8, blue: UInt8($0)) }, cursorStyle: cursor,
      cursorBlink: blink, imageStorageLimit: 1000, imageTemporaryDirectory: "/images",
      reportsTitle: true, reportsChecksum: true, checksumExtension: 9,
      allowsClipboardWrite: false, ghosttyVersion: "1.3.0")
  }

  private static func settingsJSON(_ scheme: String, _ cursor: String, _ blink: String) -> String {
    let palette = (0..<256).map { String(format: "\"#0708%02x\"", $0) }.joined(separator: ",")
    return """
      {"colorScheme":"\(scheme)","foreground":"#010203","background":"#abcdef",\
      "cursorColor":"#040506","palette":[\(palette)],"cursorStyle":"\(cursor)",\
      "cursorBlink":"\(blink)","imageStorageLimit":1000,"imageTemporaryDirectory":"/images",\
      "reportsTitle":true,"reportsChecksum":true,"checksumExtension":9,\
      "allowsClipboardWrite":false,"ghosttyVersion":"1.3.0"}
      """
  }
}
