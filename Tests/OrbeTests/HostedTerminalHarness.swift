import AppKit
import GhosttyKit
import OrbeTerminalCore
import OrbeTerminalHost
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TerminalProbe {
  struct Surroundings: Decodable {
    let environment: [String: String]
    let folder: String
    let launchInput: String
    let ownsTerminal: Bool
    let terminalModes: String
    let openFiles: [Int]
    let ignoredSignals: [Int]
    let blockedSignals: [Int]
  }

  struct Answer: Decodable {
    let columns: Int
    let rows: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let reply: String
  }

  private struct Request: Encodable {
    let output: String
    let replyEnd: String
  }

  private static let salt = UUID().uuidString
  private static let statusQuery = "\u{1b}[5n"
  private static let statusReply = "\u{1b}[0n"

  private static let script = """
    import fcntl, hashlib, json, os, signal, struct, sys, termios, tty
    folder, salt, reads_input = sys.argv[1], sys.argv[2], sys.argv[3] == "input"
    signal.alarm(120)

    def report(name, content):
        path = os.path.join(folder, name)
        with open(path + ".writing", "w") as file:
            json.dump(content, file)
        os.rename(path + ".writing", path)

    def digest(value):
        return hashlib.sha256(os.fsencode(salt + value)).hexdigest()

    def owns_terminal():
        try:
            os.close(os.open("/dev/tty", os.O_RDWR))
            return os.tcgetpgrp(0) == os.getpgrp()
        except OSError:
            return False

    def ignored(number):
        return signal.getsignal(number) == signal.SIG_IGN

    def read_until(end):
        data = b""
        while not data.endswith(end):
            data += os.read(0, 4096)
        return data

    report("surroundings", {
        "environment": {name: digest(value) for name, value in os.environ.items()},
        "folder": os.getcwd(),
        "ownsTerminal": owns_terminal(),
        "terminalModes": repr(termios.tcgetattr(0)),
        "openFiles": sorted(int(name) for name in os.listdir("/dev/fd")),
        "ignoredSignals": sorted(filter(ignored, signal.valid_signals())),
        "blockedSignals": sorted(signal.pthread_sigmask(signal.SIG_BLOCK, [])),
        "launchInput": os.read(0, 4096).decode() if reads_input else "",
    })
    tty.setraw(0)
    report("ready", {})
    count = 0
    while True:
        read_until(b".")
        with open(os.path.join(folder, "request-%d" % count)) as file:
            request = json.load(file)
        os.write(1, request["output"].encode())
        reply = read_until(request["replyEnd"].encode()).decode("latin-1")
        rows, columns, width, height = struct.unpack(
            "4H", fcntl.ioctl(0, termios.TIOCGWINSZ, bytes(8)))
        report("answer-%d" % count, {
            "columns": columns, "rows": rows, "pixelWidth": width, "pixelHeight": height,
            "reply": reply})
        count += 1

    """

  let command: String
  private let folder: URL
  private var asked = 0

  init(named name: String, readsLaunchInput: Bool = false) throws {
    folder = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let script = folder.appendingPathComponent("probe.py")
    try Self.script.write(to: script, atomically: true, encoding: .utf8)
    command =
      "/usr/bin/python3 '\(script.path)' '\(folder.path)' \(Self.salt) "
      + (readsLaunchInput ? "input" : "none")
  }

  func surroundings() throws -> Surroundings { try take("surroundings") }

  func waitUntilReady() throws {
    let _: [String: String] = try take("ready")
  }

  func ask(
    _ output: String, until replyEnd: String? = nil, typing type: (String) -> Void
  ) throws -> Answer {
    let request = Request(
      output: output + (replyEnd == nil ? Self.statusQuery : ""),
      replyEnd: replyEnd ?? Self.statusReply)
    try JSONEncoder().encode(request)
      .write(to: folder.appendingPathComponent("request-\(asked)"), options: .atomic)
    defer { asked += 1 }
    type(".")
    return try take("answer-\(asked)")
  }

  private func take<Content: Decodable>(_ name: String) throws -> Content {
    let file = folder.appendingPathComponent(name)
    pumpMain(
      until: { FileManager.default.fileExists(atPath: file.path) },
      timeout: ControlProcess.tabSettleTimeout, "\(folder.lastPathComponent) の \(name)")
    return try JSONDecoder().decode(Content.self, from: Data(contentsOf: file))
  }
}

protocol ShellTerminal: AnyObject {
  var reported: [HostedTerminal.Event] { get }
  func type(_ text: String)
  func text(scrollback: Bool) -> String
}

extension [HostedTerminal.Event] {
  var titles: [String] {
    compactMap { event in
      if case .title(let title) = event { return title }
      return nil
    }
  }

  var folders: [String] {
    compactMap { event in
      if case .workingDirectory(let folder) = event { return folder }
      return nil
    }
  }
}

final class TabShell: ShellTerminal {
  let tab: WorkspaceTab
  private let controller: WindowController
  private(set) var reported: [HostedTerminal.Event] = []

  init(_ command: String, in folder: String) throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: XCTUnwrap(WorkspacePersistence.fileURL))
    controller = WindowController(window: OrbeWindow())
    let id = try controller.controlSpawn(
      workspaceId: nil, cwd: folder, command: command, openedByJob: false
    ).get()
    tab = try XCTUnwrap(controller.controlResolveTab(id))
    let terminal = try XCTUnwrap(tab.terminalBody).terminal
    let deliver = terminal.onEvent
    terminal.onEvent = { [unowned self] event in
      record(event)
      deliver?(event)
    }
  }

  var size: TerminalSize {
    let size = ghostty_surface_size(surface.ptr)
    return TerminalSize(
      columns: size.columns, rows: size.rows, cellWidth: size.cell_width_px,
      cellHeight: size.cell_height_px)
  }

  func shellLaunch(running command: String) throws -> ShellLaunch {
    var launch = try XCTUnwrap(tab.terminalBody).launch
    launch.command = command
    return try XCTUnwrap(launch.withGhosttyLaunch(in: Ghostty.shared.app) { ShellLaunch($0) })
  }

  func type(_ text: String) { surface.paste(text) }
  func text(scrollback: Bool) -> String { surface.readText(scrollback: scrollback) ?? "" }
  func clear() { surface.performBinding("clear_screen") }
  func reset() { surface.performBinding("reset") }
  func close() throws { _ = try controller.controlCloseTab(tabId: tab.id).get() }

  func shrink() {
    let size = ghostty_surface_size(surface.ptr)
    ghostty_surface_set_size(surface.ptr, size.width_px / 2, size.height_px / 2)
  }

  func setVisible(_ isVisible: Bool) { ghostty_surface_set_occlusion(surface.ptr, isVisible) }

  func setColorScheme(_ scheme: TerminalSettings.ColorScheme) {
    ghostty_surface_set_color_scheme(
      surface.ptr, scheme == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
  }

  private var surface: GhosttySurface { tab.surface!.surface! }

  private func record(_ event: TerminalEvent) {
    switch event {
    case .title(let title): reported.append(.title(title))
    case .pwd(let path): reported.append(.workingDirectory(path))
    case .closeRequested: break
    }
  }
}

final class HostedShell: ShellTerminal {
  typealias Start = (@escaping @Sendable (HostedTerminal.Event) -> Void) throws -> HostedTerminal

  static let size = TerminalSize(columns: 80, rows: 24, cellWidth: 8, cellHeight: 16)

  private(set) var terminal: HostedTerminal!
  private let events = LockedBox<[HostedTerminal.Event]>([])

  init(_ start: Start) throws {
    terminal = try start { [events] event in events.mutate { $0.append(event) } }
  }

  static func settings(_ scheme: TerminalSettings.ColorScheme) -> TerminalSettings {
    TerminalSettings(Ghostty.shared.config, colorScheme: scheme)
  }

  var reported: [HostedTerminal.Event] { events.get() }

  var exits: [ShellExit] {
    reported.compactMap { event in
      if case .exited(let exit) = event { return exit }
      return nil
    }
  }

  func type(_ text: String) { terminal.write(Array(text.utf8)) }

  func text(scrollback: Bool = true) -> String {
    let text = LockedBox<String?>(nil)
    terminal.readText(scrollback: scrollback) { text.set($0) }
    pumpMain(until: { text.get() != nil }, "画面の文字を読み取る")
    return text.get() ?? ""
  }

  func waitForText(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { text().contains(expected) }, "画面: \(text())", file: file, line: line)
  }

  func waitForExit(file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { !exits.isEmpty }, "シェルの終了が届く", file: file, line: line)
  }

  func release() { terminal = nil }
}

struct TabAndHost {
  let tab: TabShell
  let host: HostedShell
  let tabProbe: TerminalProbe
  let hostProbe: TerminalProbe

  func ask(_ output: String, until replyEnd: String? = nil) throws
    -> (tab: TerminalProbe.Answer, host: TerminalProbe.Answer)
  {
    (
      try tabProbe.ask(output, until: replyEnd, typing: tab.type),
      try hostProbe.ask(output, until: replyEnd, typing: host.type)
    )
  }
}

extension ShellLaunch {
  static func sh(_ script: String, in folder: String = "/usr") -> ShellLaunch {
    program(["/bin/sh", "-c", script], in: folder)
  }

  static func python(_ script: String, _ arguments: String...) -> ShellLaunch {
    program(["/usr/bin/python3", "-c", script] + arguments)
  }

  static func program(_ arguments: [String], in folder: String = "/usr") -> ShellLaunch {
    ShellLaunch(
      arguments: arguments.map { Array($0.utf8) }, environment: [Array("PATH=/usr/bin:/bin".utf8)],
      workingDirectory: folder, input: [])
  }
}

extension OrbeTestCase {
  func folderWithEscapedCharacters() throws -> String {
    let folder = TestScratch.caseDir.appendingPathComponent("作業 100% #1?").path
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    return folder
  }

  func host(_ launch: ShellLaunch, size: TerminalSize = HostedShell.size) throws -> HostedShell {
    try host { onEvent in
      try HostedTerminal.start(
        launch, size: size, launchSettings: TerminalLaunchSettings(Ghostty.shared.config),
        settings: HostedShell.settings(.dark), onEvent: onEvent)
    }
  }

  func host(_ start: HostedShell.Start) throws -> HostedShell {
    let shell = try HostedShell(start)
    addTeardownBlock { [weak terminal = shell.terminal] in
      terminal?.stop()
      pumpMain(until: { !shell.exits.isEmpty }, "後片付け: シェルが終わる")
    }
    return shell
  }

  func openProbes(
    in folder: String = "/usr", readsLaunchInput: Bool = false,
    beforeHostStarts prepare: () throws -> Void = {}
  ) throws -> TabAndHost {
    let tabProbe = try TerminalProbe(named: "tab", readsLaunchInput: readsLaunchInput)
    let hostProbe = try TerminalProbe(named: "host", readsLaunchInput: readsLaunchInput)
    let tab = try TabShell(tabProbe.command, in: folder)
    try tabProbe.waitUntilReady()
    let launch = try tab.shellLaunch(running: hostProbe.command)
    try prepare()
    let host = try host(launch, size: tab.size)
    try hostProbe.waitUntilReady()
    return TabAndHost(tab: tab, host: host, tabProbe: tabProbe, hostProbe: hostProbe)
  }
}
