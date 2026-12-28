import AppKit
import Carbon.HIToolbox
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TtyDumpTab {
  enum Mode: String {
    case legacy, paste, kitty, focusReport, mouseReport, osc52Read, osc52Write, kittyRead
    case kittyReadPrimary, kittyWriteCharset, kittyWriteSpacedCharset, kittyWriteUTF16
  }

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
        "focusReport": "\\x1b[?1004h",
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
    while True:
        data = os.read(fd, 4096)
        if not data:
            break
        sys.stdout.write("GOT " + data.hex() + "\\r\\n")
        sys.stdout.flush()

    """

  let controller: WindowController
  let tab: WorkspaceTab
  private var consumed = 0

  struct NotReady: Error {}

  init(
    in controller: WindowController, mode: Mode,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    self.controller = controller
    let scriptURL = TestScratch.caseDir.appendingPathComponent("ttydump.py")
    try Self.script.write(to: scriptURL, atomically: true, encoding: .utf8)
    let tabId = try controller.controlSpawn(
      workspaceId: nil, cwd: nil,
      command: "/usr/bin/python3 \(scriptURL.path) \(mode.rawValue)", openedByJob: false
    ).get()
    tab = try XCTUnwrap(controller.controlResolveTab(tabId), file: file, line: line)
    let ready = waitUntil(ControlProcess.tabSettleTimeout) {
      self.screen().contains("READY")
    }
    guard ready else {
      XCTFail("dump が READY にならない: \(screen())", file: file, line: line)
      throw NotReady()
    }
  }

  func next(file: StaticString = #filePath, line: UInt = #line) -> String? {
    guard
      waitUntil(Self.keyTimeout, { self.received().count > self.consumed })
    else {
      XCTFail(
        "\(Self.keyTimeout) 秒で 1 バイトも届かない（受信済み \(consumed) 打）: \(screen())",
        file: file, line: line)
      return nil
    }
    defer { consumed += 1 }
    return received()[consumed]
  }

  func next(bytes byteCount: Int, file: StaticString = #filePath, line: UInt = #line) -> String? {
    var joined = ""
    var taken = 0
    let arrived = waitUntil(Self.keyTimeout) {
      let pending = self.received().dropFirst(self.consumed)
      joined = ""
      taken = 0
      for chunk in pending where joined.count < byteCount * 2 {
        joined += chunk
        taken += 1
      }
      return joined.count >= byteCount * 2
    }
    guard arrived else {
      XCTFail(
        "\(Self.keyTimeout) 秒で \(byteCount) バイト揃わない（届いたのは \(joined)）: \(screen())",
        file: file, line: line)
      return nil
    }
    consumed += taken
    return joined
  }

  static func hex(_ bytes: String) -> String {
    bytes.utf8.map { String(format: "%02x", $0) }.joined()
  }

  private func screen() -> String { tab.screenText(scrollback: true) }

  private func received() -> [String] {
    screen().split(separator: "\n").compactMap { line in
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      return trimmed.hasPrefix("GOT ") ? String(trimmed.dropFirst(4)) : nil
    }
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
  static let commandK = PhysicalKey(
    keyCode: kVK_ANSI_K, characters: "k", unmodified: "k", modifiers: .command)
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

  func useUserConfig(_ contents: String) throws {
    let userConfig = try XCTUnwrap(Config.userFileURLOverride)
    try contents.write(to: userConfig, atomically: true, encoding: .utf8)
    Ghostty.shared.reloadConfig()
    addTeardownBlock {
      try? FileManager.default.removeItem(at: userConfig)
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
