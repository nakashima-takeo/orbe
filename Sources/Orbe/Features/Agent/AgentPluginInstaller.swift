import CryptoKit
import Foundation

enum AgentPluginInstaller {
  enum Event {
    case start(String)
    case done(String, ok: Bool)
    case skip(String)
  }

  struct TimeLimits {
    var register: TimeInterval = 30
    var list: TimeInterval = 15
    var install: TimeInterval = 60
  }

  static var bundledPluginDir: URL? {
    guard let resources = BundledResources.root else { return nil }
    let dir = resources.appendingPathComponent("agent-plugin", isDirectory: true)
    let script = dir.appendingPathComponent("install.sh")
    return FileManager.default.isExecutableFile(atPath: script.path) ? dir : nil
  }

  static var stablePluginDirOverride: URL?

  static var stablePluginDir: URL? {
    if let stablePluginDirOverride { return stablePluginDirOverride }
    return StateDir.base()?.appendingPathComponent("agent-plugin", isDirectory: true)
  }

  static func pluginName(in packageDir: URL) -> String? {
    let fm = FileManager.default
    guard
      let entries = try? fm.contentsOfDirectory(
        at: packageDir.appendingPathComponent("plugins", isDirectory: true),
        includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles),
      entries.count == 1,
      (try? entries[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    else { return nil }
    return entries[0].lastPathComponent
  }

  static func materializeStablePlugin() -> URL? {
    guard let src = bundledPluginDir, let dst = stablePluginDir else { return nil }
    let fm = FileManager.default
    let tmp = dst.deletingLastPathComponent()
      .appendingPathComponent("agent-plugin.tmp-\(UUID().uuidString)", isDirectory: true)
    do {
      try fm.copyItem(at: src, to: tmp)
      guard let name = pluginName(in: tmp) else {
        try? fm.removeItem(at: tmp)
        return nil
      }
      for root in ["plugins", "codex"] {
        try Data("\(StateDir.channelBundleId)\n".utf8).write(
          to: tmp.appendingPathComponent("\(root)/\(name)/channel"))
      }
      if fm.fileExists(atPath: dst.path) {
        _ = try fm.replaceItemAt(dst, withItemAt: tmp)
      } else {
        try fm.moveItem(at: tmp, to: dst)
      }
      return dst
    } catch {
      try? fm.removeItem(at: tmp)
      return nil
    }
  }

  static func digest(of packageDir: URL) -> String? {
    let fm = FileManager.default
    guard let walker = fm.enumerator(atPath: packageDir.path) else { return nil }
    var entries: [(path: String, hash: String)] = []
    while let rel = walker.nextObject() as? String {
      guard walker.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
      guard let data = fm.contents(atPath: packageDir.appendingPathComponent(rel).path) else {
        return nil
      }
      entries.append((rel, hex(SHA256.hash(data: data))))
    }
    guard !entries.isEmpty else { return nil }
    let manifest = entries.sorted { $0.path < $1.path }.map { "\($0.path)\0\($0.hash)\n" }.joined()
    return hex(SHA256.hash(data: Data(manifest.utf8)))
  }

  private static func hex(_ digest: SHA256Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }

  @discardableResult
  // swiftlint:disable:next function_parameter_count
  static func run(
    pluginDir: URL, pluginName: String, commands: [String], shellPATH: String,
    limits: TimeLimits = TimeLimits(),
    onEvent: @escaping (Event) -> Void, onComplete: @escaping () -> Void
  ) -> Process? {
    precondition(!commands.isEmpty)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/sh")
    proc.arguments =
      [
        pluginDir.appendingPathComponent("install.sh").path, pluginDir.path, pluginName,
        String(limits.register), String(limits.list), String(limits.install),
      ] + commands
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = shellPATH
    proc.environment = env
    proc.standardInput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    let pipe = Pipe()
    proc.standardOutput = pipe

    let emit: (Data) -> Void = { lineData in
      guard let line = String(bytes: lineData, encoding: .utf8), let event = parse(line) else {
        return
      }
      DispatchQueue.main.async { onEvent(event) }
    }
    var buffer = Data()
    pipe.fileHandleForReading.readabilityHandler = { handle in
      let chunk = handle.availableData
      guard !chunk.isEmpty else {
        handle.readabilityHandler = nil
        emit(buffer)
        DispatchQueue.main.async { onComplete() }
        return
      }
      buffer.append(chunk)
      while let nl = buffer.firstIndex(of: 0x0a) {
        emit(buffer[buffer.startIndex..<nl])
        buffer.removeSubrange(buffer.startIndex...nl)
      }
    }
    do {
      try proc.run()
      return proc
    } catch {
      pipe.fileHandleForReading.readabilityHandler = nil
      DispatchQueue.main.async { onComplete() }
      return nil
    }
  }

  private static func parse(_ line: String) -> Event? {
    let parts = line.split(separator: " ")
    guard parts.count == 2 else { return nil }
    let cli = String(parts[1])
    switch parts[0] {
    case "start": return .start(cli)
    case "installed", "unchanged": return .done(cli, ok: true)
    case "error": return .done(cli, ok: false)
    case "skip-no-cli": return .skip(cli)
    default: return nil
    }
  }
}
