import Foundation
import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalWire

final class HostScreen {
  private var surface: GhosttySurface?
  private let connection: HostTerminalConnection
  private let arguments: [[UInt8]]
  private let staysOpenAfterExit: Bool
  private var snapshot: [UInt8] = []

  init(
    _ surface: GhosttySurface, connection: HostTerminalConnection, arguments: [[UInt8]],
    staysOpenAfterExit: Bool
  ) {
    self.surface = surface
    self.connection = connection
    self.arguments = arguments
    self.staysOpenAfterExit = staysOpenAfterExit
  }

  func start(size: TerminalSize?) {
    connection.startScreen(size: size) { [self] in receive($0) }
  }

  func stop() {
    // surface の破棄は main で行う。受け取りが止まるのを main で待つと、main の処理を待っている surface と固まる。
    connection.stopScreen { [self] in surface = nil }
  }

  private func receive(_ message: HostMessage) {
    guard let surface = surface?.ptr else { return }
    switch message {
    case .state(let state):
      snapshot = []
      ghostty_surface_set_password_input(surface, state.isReadingPassword)
    case .snapshot(let bytes): snapshot += bytes
    case .snapshotEnd: restore(surface)
    case .output(let bytes):
      bytes.withUnsafeBytes {
        ghostty_surface_process_output(
          surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
      }
    case .passwordInput(let isReading): ghostty_surface_set_password_input(surface, isReading)
    case .exited(let exit): finish(surface, with: exit)
    case .hello, .unsupported, .attached, .refused, .title, .workingDirectory: break
    }
  }

  private func restore(_ surface: ghostty_surface_t) {
    let isRestored = snapshot.withUnsafeBytes {
      ghostty_surface_restore_snapshot(
        surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
    }
    snapshot = []
    if !isRestored { connection.requestScreen(size: nil, as: .vt) }
  }

  private func finish(_ surface: ghostty_surface_t, with exit: ShellExit) {
    let copies = arguments.map { argument in
      (argument + [0]).withUnsafeBytes { strdup($0.bindMemory(to: CChar.self).baseAddress!) }
    }
    defer { copies.forEach { free($0) } }
    ghostty_surface_process_exit(
      surface, exit.status.exitCode, UInt64(max(0, exit.runtime / .milliseconds(1))),
      copies.map { UnsafePointer($0) } + [nil], staysOpenAfterExit)
  }
}

extension ShellExit.Status {
  fileprivate var exitCode: UInt32 {
    switch self {
    case .code(let code): UInt32(bitPattern: code)
    case .signal(let signal): UInt32(bitPattern: 128 &+ signal)
    }
  }
}
