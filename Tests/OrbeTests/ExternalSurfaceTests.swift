import AppKit
import GhosttyKit
import GhosttyVt
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ExternalSurfaceTests: OrbeTestCase {
  func testASurfaceContinuesFromTheSnapshotOfThePtyOwner() throws {
    let surface = try ExternalSurface()
    let owner = try PtyOwnerTerminal(size: surface.size)
    let history = (1...Int(surface.size.rows) + 3).map { "line \($0)" }
    owner.process("\u{1b}[?2004h" + history.joined(separator: "\r\n") + "\r\n日本語 \u{1b}[3")

    XCTAssertTrue(surface.restore(try owner.snapshot()))
    surface.process("1mred")
    surface.paste("pasted")

    XCTAssertEqual(surface.screenText(), (history + ["日本語 red"]).joined(separator: "\n"))
    let bracketed = "\u{1b}[200~pasted\u{1b}[201~"
    pumpMain(until: { surface.written == bracketed }, "届いた入力: \(surface.written.debugDescription)")
  }

  func testEachRequestInTheOutputIsAnsweredByOneSideOnly() throws {
    let surface = try ExternalSurface()
    let owner = try PtyOwnerTerminal(size: surface.size)
    let cursorPositionQuery = "\u{1b}[6n"
    let clipboardWrite =
      "\u{1b}]5522;type=write\u{1b}\\"
      + "\u{1b}]5522;type=wdata:mime=dGV4dC9wbGFpbg==;aGk=\u{1b}\\"
      + "\u{1b}]5522;type=wdata\u{1b}\\"

    for process in [owner.process, surface.process] {
      process(cursorPositionQuery + clipboardWrite)
    }

    let clipboardReply = "\u{1b}]5522;type=write:status=DONE\u{1b}\\"
    pumpMain(until: { surface.written?.hasSuffix(clipboardReply) == true }, "クリップボードの要求への応答")
    XCTAssertEqual(surface.written, clipboardReply, "端末画面")
    XCTAssertEqual(owner.written, "\u{1b}[1;1R", "PTY の持ち主")
  }

  func testEnvironmentGivenToALaunchDoesNotReachLaterLaunches() throws {
    let name = "ORBE_TEST_LAUNCH"
    let userConfig = try XCTUnwrap(Config.userFileURLOverride)
    try "env = \(name)=configured\n".write(to: userConfig, atomically: true, encoding: .utf8)
    Ghostty.shared.reloadConfig()
    addTeardownBlock {
      try FileManager.default.removeItem(at: userConfig)
      Ghostty.shared.reloadConfig()
    }

    for round in 1...3 {
      let given = "given \(round)"
      XCTAssertTrue(
        try launchedValue(of: name, given: given) == given, "\(round) 回目: 渡した値にならない")
      XCTAssertTrue(
        try launchedValue(of: name, given: nil) == "configured", "\(round) 回目の後: 設定の値にならない")
    }
  }

  private func launchedValue(of name: String, given value: String?) throws -> String? {
    try name.withCString { key in
      try (value ?? "").withCString { given in
        var env = [ghostty_env_var_s(key: key, value: given)]
        return try env.withUnsafeMutableBufferPointer { env in
          var config = ghostty_surface_config_new()
          config.env_vars = env.baseAddress
          config.env_var_count = value == nil ? 0 : env.count
          let launch = try XCTUnwrap(ghostty_launch_new(Ghostty.shared.app, &config))
          defer { ghostty_launch_free(launch) }
          var entry = launch.pointee.env
          while let variable = entry?.pointee {
            if strncmp(variable, "\(name)=", name.utf8.count + 1) == 0 {
              return String(cString: variable + name.utf8.count + 1)
            }
            entry = entry?.advanced(by: 1)
          }
          return nil
        }
      }
    }
  }
}

private final class PtyOwnerTerminal {
  private static let longestUnfinishedSequence = 1 << 20

  private let terminal: GhosttyTerminal
  private var received = Data()

  var written: String? { String(bytes: received, encoding: .utf8) }

  init(size: ghostty_surface_size_s) throws {
    var created: GhosttyTerminal?
    _ = ghostty_terminal_new(nil, &created, size.columns, size.rows)
    terminal = try XCTUnwrap(created)
    var continuation = Self.longestUnfinishedSequence
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &continuation)
    var isClipboardExternal = true
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_EXTERNAL, &isClipboardExternal)
    ghostty_terminal_set(
      terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
    let write: GhosttyTerminalWritePtyFn = { _, userdata, bytes, count in
      let owner = Unmanaged<PtyOwnerTerminal>.fromOpaque(userdata!).takeUnretainedValue()
      owner.received.append(bytes!, count: count)
    }
    ghostty_terminal_set(
      terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(write, to: UnsafeRawPointer.self))
  }

  deinit { ghostty_terminal_free(terminal) }

  func process(_ output: String) {
    let bytes = Array(output.utf8)
    ghostty_terminal_vt_write(terminal, bytes, bytes.count)
  }

  func snapshot() throws -> Data {
    var bytes: UnsafeMutablePointer<UInt8>?
    var count = 0
    _ = ghostty_snapshot_encode_alloc(terminal, nil, &bytes, &count)
    defer { ghostty_free(nil, bytes, count) }
    return Data(bytes: try XCTUnwrap(bytes), count: count)
  }
}

private final class ExternalSurface {
  private let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
  private let output = DispatchQueue(label: "dev.orbe.tests.external-surface")
  private let received = LockedBox(Data())
  private let surface: ghostty_surface_t

  var written: String? { String(bytes: received.get(), encoding: .utf8) }
  var size: ghostty_surface_size_s { ghostty_surface_size(surface) }

  init() throws {
    var external = ghostty_surface_external_s(
      userdata: Unmanaged.passUnretained(received).toOpaque(),
      write_cb: { userdata, bytes, count in
        let arrived = Data(bytes: bytes!, count: Int(count))
        Unmanaged<LockedBox<Data>>.fromOpaque(userdata!).takeUnretainedValue()
          .mutate { $0.append(arrived) }
      },
      resize_cb: { _, _, _, _, _ in }, clear_cb: { _ in }, reset_cb: { _ in })
    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform.macos.nsview = Unmanaged.passUnretained(view).toOpaque()
    config.scale_factor = 1
    surface = try withUnsafePointer(to: &external) { external in
      config.external = external
      return try XCTUnwrap(ghostty_surface_new(Ghostty.shared.app, &config))
    }
    ghostty_surface_set_size(surface, UInt32(view.bounds.width), UInt32(view.bounds.height))
  }

  deinit { ghostty_surface_free(surface) }

  func process(_ output: String) {
    handOver(Data(output.utf8)) {
      ghostty_surface_process_output($0, $1, $2)
      return true
    }
  }

  func restore(_ snapshot: Data) -> Bool {
    handOver(snapshot, to: ghostty_surface_restore_snapshot)
  }

  func paste(_ text: String) {
    ghostty_surface_text(surface, text, UInt(text.utf8.count))
  }

  func screenText() -> String? {
    let selection = ghostty_selection_s(
      top_left: ghostty_point_s(
        tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
      bottom_right: ghostty_point_s(
        tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
      rectangle: false)
    var text = ghostty_text_s()
    guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
    defer { ghostty_surface_free_text(surface, &text) }
    return String(
      bytes: UnsafeRawBufferPointer(start: text.text, count: Int(text.text_len)), encoding: .utf8)
  }

  @discardableResult
  private func handOver(
    _ bytes: Data, to call: @escaping (ghostty_surface_t, UnsafePointer<CChar>?, UInt) -> Bool
  ) -> Bool {
    let result = LockedBox<Bool?>(nil)
    output.async { [surface] in
      result.set(
        bytes.withUnsafeBytes {
          call(surface, $0.bindMemory(to: CChar.self).baseAddress, UInt($0.count))
        })
    }
    pumpMain(until: { result.get() != nil }, "端末画面が受け取り終える")
    return result.get() == true
  }
}
