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
}
