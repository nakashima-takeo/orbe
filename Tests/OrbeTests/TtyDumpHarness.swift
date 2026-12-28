import AppKit
import Carbon.HIToolbox
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TtyDumpStream {
  enum Mode: String {
    case legacy, paste, kitty, focusReport, mouseReport, osc52Read, osc52Write, kittyRead
    case kittyReadPrimary, kittyWriteCharset, kittyWriteSpacedCharset, kittyWriteUTF16
  }

  struct NotReady: Error {}

  static let osc52WrittenText = "osc52-written"
  static let kittyWrittenText = "kitty-written"
  static let keyTimeout: TimeInterval = 5

  private static let script = """
    import base64, os, sys, tty
    mode = sys.argv[1]
    def b64(text, encoding="utf-8"):
        return base64.b64encode(text.encode(encoding)).decode()
    def kitty_write(mime, encoding="utf-8"):
        body = b64("\(kittyWrittenText)", encoding)
        return ("\\x1b]5522;type=write\\x1b\\\\"
            + "\\x1b]5522;type=wdata:mime=" + b64(mime) + ";" + body + "\\x1b\\\\"
            + "\\x1b]5522;type=wdata\\x1b\\\\")
    kitty_read = "\\x1b]5522;type=read;" + b64("text/plain") + "\\x1b\\\\"
    fd = sys.stdin.fileno()
    tty.setraw(fd)
    enter = {
        "legacy": "",
        "paste": "\\x1b[?2004h",
        "kitty": "\\x1b[>1u",
        "focusReport": "",
        "mouseReport": "\\x1b[?1003h\\x1b[?1006h",
        "osc52Read": "\\x1b]52;c;?\\x07" + kitty_read,
        "osc52Write": "\\x1b]52;c;" + b64("\(osc52WrittenText)") + "\\x07" + kitty_read,
        "kittyRead": kitty_read,
        "kittyReadPrimary": "\\x1b]5522;type=read:loc=primary;" + b64("text/plain") + "\\x1b\\\\",
        "kittyWriteCharset": kitty_write("text/plain;charset=utf-8"),
        "kittyWriteSpacedCharset": kitty_write("text/plain; charset=UTF-8"),
        "kittyWriteUTF16": kitty_write("text/plain;charset=utf-16", "utf-16-le"),
    }[mode]
    sys.stdout.write("\\x1b[H\\x1b[2J\\x1b[3J" + enter + "READY\\r\\n")
    sys.stdout.flush()
    if mode == "focusReport":
        signal = os.read(fd, 1)
        if not signal:
            sys.exit(0)
        if signal != b"!":
            sys.stdout.write("UNEXPECTED " + signal.hex() + ".\\r\\n")
            sys.stdout.flush()
            sys.exit(1)
        sys.stdout.write("\\x1b[?1004hARMED\\r\\n")
        sys.stdout.flush()
    while True:
        data = os.read(fd, 4096)
        if not data:
            break
        sys.stdout.write("GOT " + data.hex() + ".\\r\\n")
        sys.stdout.flush()

    """

  private let surface: SurfaceView
  private var consumedHex = 0

  static func hex(_ bytes: String) -> String {
    bytes.utf8.map { String(format: "%02x", $0) }.joined()
  }

  static func writeScript() throws -> URL {
    let scriptURL = TestScratch.caseDir.appendingPathComponent("ttydump.py")
    try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    return scriptURL
  }

  init(
    surface: SurfaceView, mode: Mode,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    self.surface = surface
    let ready = waitUntil(ControlProcess.tabSettleTimeout) { self.hasLine("READY") }
    guard ready else {
      XCTFail("端末の起動待機中に READY を確認できませんでした。\n\(screen())", file: file, line: line)
      throw NotReady()
    }
    guard mode == .focusReport else { return }
    surface.pasteText("!")
    let completed = waitUntil(ControlProcess.tabSettleTimeout) {
      self.hasLine("ARMED") || self.hasUnexpectedLine()
    }
    guard completed, hasLine("ARMED") else {
      XCTFail("フォーカス通知の有効化時に ARMED を確認できませんでした。\n\(screen())", file: file, line: line)
      throw NotReady()
    }
  }

  func next(file: StaticString = #filePath, line: UInt = #line) -> String? {
    var snapshot = ""
    let arrived = waitUntil(Self.keyTimeout) {
      snapshot = self.hexStream()
      return snapshot.count > self.consumedHex
    }
    guard arrived else {
      XCTFail(
        "\(Self.keyTimeout) 秒以内の新規受信なし（受信済み \(consumedHex / 2) バイト）\n\(screen())",
        file: file, line: line)
      return nil
    }
    let delta = String(snapshot.dropFirst(consumedHex))
    consumedHex = snapshot.count
    return delta
  }

  func next(bytes byteCount: Int, file: StaticString = #filePath, line: UInt = #line) -> String? {
    precondition(byteCount > 0)
    let needed = byteCount * 2
    var snapshot = ""
    let arrived = waitUntil(Self.keyTimeout) {
      snapshot = self.hexStream()
      return snapshot.count - self.consumedHex >= needed
    }
    guard arrived else {
      let partial = String(snapshot.dropFirst(consumedHex))
      XCTFail(
        "\(byteCount) バイトの受信タイムアウト（\(Self.keyTimeout) 秒、受信データ \(partial)）\n\(screen())",
        file: file, line: line)
      return nil
    }
    let bytes = String(snapshot.dropFirst(consumedHex).prefix(needed))
    consumedHex += needed
    return bytes
  }

  private func screen() -> String { surface.controlReadText(scrollback: true) ?? "" }

  private func trimmedLines() -> [String] {
    screen().split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
  }

  private func hasLine(_ exact: String) -> Bool {
    trimmedLines().contains(exact)
  }

  private func hasUnexpectedLine() -> Bool {
    trimmedLines().contains { $0.hasPrefix("UNEXPECTED ") && $0.hasSuffix(".") }
  }

  private func hexStream() -> String {
    var hex = ""
    for line in trimmedLines() where line.hasPrefix("GOT ") && line.hasSuffix(".") {
      hex.append(contentsOf: line.dropFirst(4).dropLast())
    }
    return hex
  }
}

final class TtyDumpSurface {
  let window: OrbeWindow
  let surface: SurfaceView
  let stream: TtyDumpStream

  init(
    in window: OrbeWindow = OrbeWindowFake(), mode: TtyDumpStream.Mode,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let scriptURL = try TtyDumpStream.writeScript()
    let surface = SurfaceView(frame: window.contentLayoutRect, cwd: TestScratch.caseDir.path)
    surface.initialCommand = "/usr/bin/python3 \(scriptURL.path) \(mode.rawValue)"
    self.window = window
    self.surface = surface
    window.contentView = surface
    do {
      stream = try TtyDumpStream(surface: surface, mode: mode, file: file, line: line)
    } catch {
      if window.contentView === surface { window.contentView = nil }
      throw error
    }
  }

  deinit {
    MainActor.assumeIsolated {
      if window.contentView === surface { window.contentView = nil }
    }
  }

  func next(file: StaticString = #filePath, line: UInt = #line) -> String? {
    stream.next(file: file, line: line)
  }

  func next(bytes byteCount: Int, file: StaticString = #filePath, line: UInt = #line) -> String? {
    stream.next(bytes: byteCount, file: file, line: line)
  }
}

final class TtyDumpTab {
  typealias Mode = TtyDumpStream.Mode
  typealias NotReady = TtyDumpStream.NotReady

  static let osc52WrittenText = TtyDumpStream.osc52WrittenText
  static let kittyWrittenText = TtyDumpStream.kittyWrittenText
  static let keyTimeout = TtyDumpStream.keyTimeout

  static func hex(_ bytes: String) -> String { TtyDumpStream.hex(bytes) }

  let controller: WindowController
  let tab: WorkspaceTab
  let stream: TtyDumpStream

  init(
    in controller: WindowController, mode: Mode,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(
      controller.presentedOverlay, .none, "端末起動の前提条件はオーバーレイの非表示", file: file, line: line)
    self.controller = controller
    let scriptURL = try TtyDumpStream.writeScript()
    let tabId = try controller.controlSpawn(
      workspaceId: nil, cwd: nil,
      command: "/usr/bin/python3 \(scriptURL.path) \(mode.rawValue)", openedByJob: false
    ).get()
    let tab = try XCTUnwrap(controller.controlResolveTab(tabId), file: file, line: line)
    self.tab = tab
    let surface = try XCTUnwrap(tab.surface, file: file, line: line)
    stream = try TtyDumpStream(surface: surface, mode: mode, file: file, line: line)
  }

  func next(file: StaticString = #filePath, line: UInt = #line) -> String? {
    stream.next(file: file, line: line)
  }

  func next(bytes byteCount: Int, file: StaticString = #filePath, line: UInt = #line) -> String? {
    stream.next(bytes: byteCount, file: file, line: line)
  }
}

struct PhysicalKey {
  let keyCode: Int
  let characters: String
  let unmodified: String
  let modifiers: NSEvent.ModifierFlags

  static let a = PhysicalKey(keyCode: kVK_ANSI_A, characters: "a", unmodified: "a", modifiers: [])
  static let shiftA = PhysicalKey(
    keyCode: kVK_ANSI_A, characters: "A", unmodified: "A", modifiers: .shift)
  static let ctrlC = PhysicalKey(
    keyCode: kVK_ANSI_C, characters: "\u{03}", unmodified: "c", modifiers: .control)
  static let enter = PhysicalKey(
    keyCode: kVK_Return, characters: "\r", unmodified: "\r", modifiers: [])
  static let optionB = PhysicalKey(
    keyCode: kVK_ANSI_B, characters: "∫", unmodified: "b", modifiers: .option)
  static let shiftBackspace = PhysicalKey(
    keyCode: kVK_Delete, characters: "\u{7f}", unmodified: "\u{7f}", modifiers: .shift)
  static let optionBackspace = PhysicalKey(
    keyCode: kVK_Delete, characters: "\u{7f}", unmodified: "\u{7f}", modifiers: .option)
  static let commandS = PhysicalKey(
    keyCode: kVK_ANSI_S, characters: "s", unmodified: "s", modifiers: .command)

  func event(_ kind: NSEvent.EventType, in window: NSWindow?) -> NSEvent {
    NSEvent.keyEvent(
      with: kind, location: .zero, modifierFlags: modifiers, timestamp: 0,
      windowNumber: window?.windowNumber ?? 0, context: nil,
      characters: characters, charactersIgnoringModifiers: unmodified, isARepeat: false,
      keyCode: UInt16(keyCode))!
  }

  func type(into surface: SurfaceView) {
    surface.keyDown(with: event(.keyDown, in: surface.window))
    surface.keyUp(with: event(.keyUp, in: surface.window))
  }
}

extension OrbeTestCase {
  func stageCuratedDefaults() throws {
    let root = try XCTUnwrap(BundledResources.root)
    let staged = root.appendingPathComponent("orbe-defaults.conf")
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    try FileManager.default.copyItem(
      at: repoRoot.appendingPathComponent("app/orbe-defaults.conf"), to: staged)
    Ghostty.shared.reloadConfig()
    addTeardownBlock {
      try? FileManager.default.removeItem(at: staged)
      Ghostty.shared.reloadConfig()
    }
  }

  func dump(_ mode: TtyDumpTab.Mode, window: OrbeWindow = OrbeWindow()) throws -> TtyDumpTab {
    if AppStatePersistence.load()?.preferredLanguage == nil {
      AppStatePersistence.update { $0.preferredLanguage = Language.ja.rawValue }
    }
    let fixture = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(fixture).write(to: workspacesFile())
    return try TtyDumpTab(in: WindowController(window: window), mode: mode)
  }
}
