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

  private func launch(_ connection: HostTerminalConnection, over descriptor: Int32) throws {
    try connection.launch(
      .sh("true"), as: Self.id, size: HostedShell.size,
      settings: HostTerminalSettings(Ghostty.shared.config, colorScheme: .dark), over: descriptor)
  }

  func testTheEndOfAnAbandonedConnectionDoesNotEndTheNextOne() throws {
    let exit = ShellExit(status: .code(7), runtime: .zero)
    let connection = HostTerminalConnection()
    var events: [HostTerminalConnection.Event] = []
    connection.onEvent = { events.append($0) }
    let shown = LockedBox<[HostMessage]>([])
    let release = DispatchSemaphore(value: 0)
    connection.startScreen { message in
      shown.mutate { $0.append(message) }
      if case .hello = message { release.wait() }
    }
    let (first, abandoned) = connectedPair()
    try launch(connection, over: first)
    abandoned.send(.hello(ghosttyCommit: nil, executable: nil))
    pumpMain(until: { shown.get().count == 1 }, "前の接続の受け取りが、名乗りの処理で止まる")

    XCTAssertTrue(connection.abandonLaunch())
    let (second, current) = connectedPair()
    try launch(connection, over: second)
    current.send(.attached, .state(.blank), .exited(exit))
    XCTAssertTrue(holds(for: 0.2) { shown.get().count == 1 }, "前提: 前の接続の終わりが、後から届く")
    release.signal()
    pumpMain(until: { shown.get().contains(.state(.blank)) }, "次の接続の状態が届く")
    XCTAssertTrue(holds(for: 0.2) { !shown.get().contains(.exited(exit)) }, "画面より先に終了が届く")
    current.send(.screenEnd)

    pumpMain(until: { events.last == .exited(exit) }, "シェルの終了が届く: \(events)")
    XCTAssertEqual(shown.get().suffix(2), [.screenEnd, .exited(exit)])
    XCTAssertFalse(events.contains(.disconnected))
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
      .apply(settings), .setVisible(true), .requestScreen(size: nil, encoding: .vt),
    ]
    for _ in 1...200 {
      let connection = HostTerminalConnection()
      connection.startScreen { [unowned connection] message in
        if message == .attached { connection.requestScreen(size: nil) }
      }
      let (descriptor, host) = connectedPair()
      // 要求より先に送っておくと、最も早く届いた応答と同じになる。
      host.send(.attached)
      nextTurn()

      connection.open(Self.id, settings: settings, isVisible: true, over: descriptor)

      pumpMain(until: { host.requests.count == expected.count + 1 }, "\(host.requests)")
      let requests = host.requests.filter { $0 != .open(Self.id) }
      guard requests == expected else { return XCTFail("\(requests)") }
      connection.close()
    }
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
