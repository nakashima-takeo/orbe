import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HostTerminalConnectionTests: OrbeTestCase {
  private static let id = TerminalID(1)

  private func settings(foreground red: UInt8) -> TerminalSettings {
    var settings = HostedShell.settings(.dark)
    settings.foreground = .init(red: red, green: 0, blue: 0)
    return settings
  }

  private func launch(
    _ connection: HostTerminalConnection, _ script: String = "true", input: [UInt8] = [],
    over descriptor: Int32
  ) throws {
    var launch = ShellLaunch.sh(script)
    launch.input = input
    try connection.launch(
      launch, as: Self.id, size: HostedShell.size,
      settings: HostTerminalSettings(Ghostty.shared.config, colorScheme: .dark), over: descriptor)
  }

  func testTheLateEndOfAnAbandonedConnectionDoesNotEndTheNextOne() throws {
    let exit = ShellExit(status: .code(7), runtime: .zero)
    let connection = HostTerminalConnection()
    var events: [HostTerminalConnection.Event] = []
    connection.onEvent = { events.append($0) }
    let shown = LockedBox<[HostMessage]>([])
    connection.startScreen { message in shown.mutate { $0.append(message) } }
    let (first, abandoned) = socketPair()
    try launch(connection, String(repeating: " ", count: 1024 * 1024), over: first)
    stallSending(on: first, to: abandoned)
    XCTAssertTrue(connection.abandonLaunch())

    let (second, current) = connectedPair()
    try launch(connection, over: second)
    current.send(.attached, .state(.blank), .exited(exit), .title("after the exit"))
    pumpMain(until: { events.contains(.title("after the exit")) }, "次の接続の終了を受け取る")
    let abandonedSocket = identity(of: first)
    close(abandoned)
    pumpMain(until: { identity(of: first) != abandonedSocket }, "捨てた接続を閉じる")
    current.send(.title("after the late end"))
    pumpMain(until: { events.contains(.title("after the late end")) }, "捨てた接続の終わりより後の知らせを受け取る")
    XCTAssertFalse(
      shown.get().contains(.exited(exit)),
      "画面より先に終了が届く。接続の終わりと知らせを、同じキューで順に受け取ることを前提にした時点なので、受け取り方を変えたら見直す")
    current.send(.screenEnd)

    pumpMain(until: { events.last == .exited(exit) }, "シェルの終了が届く: \(events)")
    XCTAssertEqual(shown.get().suffix(2), [.screenEnd, .exited(exit)])
    XCTAssertFalse(events.contains(.disconnected))
  }

  // 閉じたファイル記述子の番号は、すぐに別のファイルに使われることがある。
  private func identity(of socket: Int32) -> ino_t? {
    var status = stat()
    return fstat(socket, &status) == 0 ? status.st_ino : nil
  }

  // 接続の終わりは、送信が終わった後に届く。相手が読むまで書き込みが戻らない形にして、終わりを遅らせる。
  private func stallSending(on screen: Int32, to host: Int32) {
    XCTAssertEqual(fcntl(screen, F_SETFL, fcntl(screen, F_GETFL) & ~O_NONBLOCK), 0)
    var bytes = [UInt8](repeating: 0, count: 64 * 1024)
    XCTAssertGreaterThan(read(host, &bytes, bytes.count), 0)
    pumpMain(
      until: { recv(host, &bytes, 1, MSG_PEEK | MSG_DONTWAIT) == 1 }, "前提: 続きの書き込みが、相手を待っている")
  }

  func testALaunchTooLargeForTheHostFailsWithoutBeingSent() {
    let requests: [String: (script: String, input: [UInt8])] = [
      "コマンド": (String(repeating: " ", count: Frame.payloadLimit), []),
      "入力": ("true", [UInt8](repeating: 0x20, count: LaunchRequest.inputLimit + 1)),
    ]
    for (name, (script, input)) in requests {
      let connection = HostTerminalConnection()
      let (descriptor, host) = connectedPair()

      XCTAssertThrowsError(try launch(connection, script, input: input, over: descriptor), name) {
        XCTAssertEqual($0 as? Refusal, .launchFailed(errno: E2BIG), name)
      }

      pumpMain(until: { host.isClosed }, "\(name): 接続を閉じる")
      XCTAssertTrue(host.requests.isEmpty, name)
    }
  }

  func testOnlyTheLatestSettingsAreSentAndTheyComeFirst() throws {
    let connection = HostTerminalConnection()
    let (first, abandoned) = connectedPair()
    try launch(connection, over: first)
    connection.apply(settings(foreground: 1))
    connection.setVisible(false)
    XCTAssertTrue(connection.abandonLaunch())
    let (second, launched) = connectedPair()
    try launch(connection, over: second)
    launched.send(.attached)
    pumpMain(until: { launched.requests.contains(.setVisible(false)) }, "溜めた操作が届く")
    XCTAssertFalse(
      launched.requests.contains(.apply(settings(foreground: 1))), "起動の要求より古い設定に戻している")

    let reopened = HostTerminalConnection()
    let (third, opened) = connectedPair()
    reopened.open(Self.id, settings: settings(foreground: 2), isVisible: true, over: third)
    reopened.apply(settings(foreground: 3))
    reopened.apply(settings(foreground: 4))
    opened.send(.attached)
    pumpMain(until: { opened.requests.contains(.setVisible(true)) }, "溜めた操作が届く")
    reopened.apply(settings(foreground: 5))
    pumpMain(until: { opened.requests.last == .apply(settings(foreground: 5)) }, "結び付いた後の設定")
    XCTAssertEqual(
      opened.requests,
      [
        .open(Self.id), .apply(settings(foreground: 4)), .setVisible(true),
        .apply(settings(foreground: 5)),
      ])
    withExtendedLifetime(abandoned) {}
  }

  func testTheScreenIsRequestedAfterTheSettingsHoweverSoonTheHostAnswers() throws {
    let settings = settings(foreground: 1)
    let expected: [ScreenMessage] = [
      .apply(settings), .setVisible(true), .requestScreen(size: HostedShell.size, encoding: .vt),
    ]
    for _ in 1...200 {
      let connection = HostTerminalConnection()
      connection.startScreen { [unowned connection] message in
        if message == .attached { connection.requestScreen(size: HostedShell.size) }
      }
      let (descriptor, host) = connectedPair()
      // 要求より先に送っておくと、最も早く届いた応答と同じになる。
      host.send(.attached)
      host.flush()

      connection.open(Self.id, settings: settings, isVisible: true, over: descriptor)

      pumpMain(until: { host.requests.count == expected.count + 1 }, "\(host.requests)")
      let requests = host.requests.filter { $0 != .open(Self.id) }
      guard requests == expected else { return XCTFail("\(requests)") }
      connection.close()
    }
  }

  func testOnlyTheRequestThatBindsTheConnectionIsRefusedAsUnsupported() {
    let connection = HostTerminalConnection()
    defer { connection.close() }
    var events: [HostTerminalConnection.Event] = []
    connection.onEvent = { events.append($0) }
    let (descriptor, host) = connectedPair()
    connection.open(Self.id, settings: settings(foreground: 1), isVisible: true, over: descriptor)

    host.send(.unsupported(kind: 250), .title("next"))
    pumpMain(until: { !events.isEmpty }, "次の知らせが届く")
    XCTAssertEqual(events, [.title("next")], "ほかの要求への返答で、開く要求が拒否されたとみなした")
    host.send(.unsupported(kind: ScreenMessage.open(Self.id).frames[0].kind))

    pumpMain(until: { events.count == 2 }, "開く要求の拒否が届く")
    XCTAssertEqual(events.last, .refused(.unknown))
  }

  func testTheCurrentStateTellsTheFolderBeforeTheTitle() {
    let connection = HostTerminalConnection()
    defer { connection.close() }
    var events: [HostTerminalConnection.Event] = []
    connection.onEvent = { events.append($0) }
    let (descriptor, host) = connectedPair()
    connection.open(Self.id, settings: settings(foreground: 1), isVisible: true, over: descriptor)
    var state = TerminalState.blank
    (state.title, state.workingDirectory) = ("/usr", "/usr")

    host.send(.attached, .state(state))

    pumpMain(until: { events.contains(.caughtUp) }, "今の状態が届く")
    XCTAssertEqual(events, [.attached, .workingDirectory("/usr"), .title("/usr"), .caughtUp])
  }

  func testAScreenReplacedBeforeItIsShownIsNotReportedAsShown() {
    let connection = HostTerminalConnection()
    defer { connection.close() }
    var events: [HostTerminalConnection.Event] = []
    connection.onEvent = { events.append($0) }
    let (descriptor, host) = connectedPair()
    connection.open(Self.id, settings: settings(foreground: 1), isVisible: true, over: descriptor)
    var next = TerminalState.blank
    next.title = "next"
    host.send(.attached, .state(.blank), .screenEnd, .state(next))
    pumpMain(until: { events.contains(.title("next")) }, "次の画面が届き始める")

    let later = HostTerminalConnection()
    defer { later.close() }
    let (laterDescriptor, laterHost) = connectedPair()
    later.open(Self.id, settings: settings(foreground: 1), isVisible: true, over: laterDescriptor)
    laterHost.send(.attached, .state(.blank), .screenEnd)
    pumpMain(until: { laterHost.requests.contains(.screenShown) }, "後から届いた、別の接続の画面を映し終える")

    XCTAssertFalse(host.requests.contains(.screenShown), "次の画面に替わったのに、前の画面を映し終えたと伝えた")
    host.send(.screenEnd)
    pumpMain(until: { host.requests.contains(.screenShown) }, "次の画面を映し終える")
  }
}
