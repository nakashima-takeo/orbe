import Foundation
import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalWire

final class HostScreen {
  let connection: HostTerminalConnection
  private let arguments: [[UInt8]]
  private let staysOpenAfterExit: Bool
  private var surface: GhosttySurface?
  private var snapshot: [UInt8] = []
  private var isReadingPassword = false
  private let lock = NSLock()
  private var size: TerminalSize?
  private var awaitsSize = false
  private var hasResizedSinceRequest = false

  init(
    _ connection: HostTerminalConnection, arguments: [[UInt8]], staysOpenAfterExit: Bool
  ) {
    self.connection = connection
    self.arguments = arguments
    self.staysOpenAfterExit = staysOpenAfterExit
  }

  func start(_ surface: GhosttySurface) {
    self.surface = surface
    connection.startScreen { [self] in receive($0) }
    lock.withLock {
      if size == nil { awaitsSize = true } else { requestScreen() }
    }
  }

  // surface のロックの中から呼ばれるので、surface の関数を呼ばず、待たない。
  func resize(_ size: TerminalSize) {
    lock.withLock {
      self.size = size
      hasResizedSinceRequest = true
      connection.resize(size)
      if awaitsSize {
        awaitsSize = false
        requestScreen()
      }
    }
  }

  func stop() {
    lock.withLock { awaitsSize = false }
    // surface の破棄は main で行う。受け取りが止まるのを main で待つと、main の処理を待っている surface とデッドロックする。
    connection.stopScreen { [self] in surface = nil }
  }

  private func requestScreen(as encoding: ScreenEncoding? = nil) {
    hasResizedSinceRequest = false
    connection.requestScreen(size: size, as: encoding)
  }

  private func receive(_ message: HostMessage) {
    guard let surface = surface?.ptr else { return }
    switch message {
    case .state(let state):
      snapshot = []
      isReadingPassword = state.isReadingPassword
    case .snapshot(let bytes): snapshot += bytes
    case .screenEnd:
      if snapshot.isEmpty { requestAgainIfResized() } else { restore(surface) }
      // VT 形式の書き出しの先頭にある端末の初期化は、surface のこの状態も消す。
      ghostty_surface_set_password_input(surface, isReadingPassword)
    case .output(let bytes):
      bytes.withUnsafeBytes {
        ghostty_surface_process_output(
          surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
      }
    case .passwordInput(let isReading): ghostty_surface_set_password_input(surface, isReading)
    case .exited(let exit): finish(surface, with: exit)
    case .hello, .unsupported, .attached, .refused, .title, .workingDirectory, .swapRefused: break
    }
  }

  private func restore(_ surface: ghostty_surface_t) {
    let isRestored = snapshot.withUnsafeBytes {
      ghostty_surface_restore_snapshot(
        surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
    }
    snapshot = []
    if !isRestored { lock.withLock { requestScreen(as: .vt) } }
  }

  // VT 形式の書き出しは、端末ホストと違う大きさの surface が読むと、行とカーソルの位置がずれる。
  private func requestAgainIfResized() {
    lock.withLock {
      if hasResizedSinceRequest { requestScreen(as: .vt) }
    }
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
