import Foundation
import JavaScriptCore

struct CompletionChoice: Equatable {
  let value: String
  let description: String
  let insertValue: String?
  let commitValue: String?
  let appendSpace: Bool
  let type: String?

  init(
    value: String,
    description: String,
    insertValue: String? = nil,
    commitValue: String? = nil,
    appendSpace: Bool = true,
    type: String? = nil
  ) {
    self.value = value
    self.description = description
    self.insertValue = insertValue
    self.commitValue = commitValue
    self.appendSpace = appendSpace
    self.type = type
  }

  func text(advance: Bool) -> String {
    advance ? (insertValue ?? value) : (commitValue ?? insertValue ?? value)
  }
}

struct CompletionResult {
  let choices: [CompletionChoice]
  let replaceLength: Int
  let query: String
  let commandPath: [String]

  static let empty = CompletionResult(choices: [], replaceLength: 0, query: "", commandPath: [])
}

final class CompletionEngine {
  nonisolated(unsafe) static let shared = CompletionEngine()

  private let queue = DispatchQueue(label: "dev.orbe.completion.js")
  private var context: JSContext?
  private var ready = false
  private var failed = false

  private var execCache: [String: (value: String, expires: Date)] = [:]
  private let execTTL: TimeInterval = 3
  private let execTimeout: TimeInterval = 2

  static var bundlePath: String? {
    guard let resources = BundledResources.root else { return nil }
    let path = resources.appendingPathComponent("completion-engine.js").path
    return FileManager.default.isReadableFile(atPath: path) ? path : nil
  }

  func suggestions(
    buffer: String, cursor: Int, cwd: String, _ done: @escaping (CompletionResult) -> Void
  ) {
    let chars = Array(buffer.unicodeScalars)
    let cur = max(0, min(cursor, chars.count))
    let leftText = String(String.UnicodeScalarView(chars[0..<cur]))
    queue.async { [weak self] in
      guard let self else { return }
      let result = self.compute(leftText: leftText, cwd: cwd)
      DispatchQueue.main.async { done(result) }
    }
  }

  private func compute(leftText: String, cwd: String) -> CompletionResult {
    guard let ctx = ensureContext() else { return .empty }

    ctx.setObject(leftText, forKeyedSubscript: "__orbe_buffer" as NSString)
    ctx.setObject(cwd, forKeyedSubscript: "__orbe_cwd" as NSString)
    ctx.evaluateScript("__orbe_run()")
    guard let value = ctx.objectForKeyedSubscript("__orbe_result"), !value.isNull,
      let json = value.toString()
    else { return .empty }
    return Self.decodeResult(from: json)
  }

  static func decodeResult(from json: String) -> CompletionResult {
    guard let data = json.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return .empty }

    let replaceLength = obj["replaceLength"] as? Int ?? 0
    let rawChoices = obj["suggestions"] as? [[String: Any]] ?? []
    let choices = rawChoices.compactMap { item -> CompletionChoice? in
      guard let value = item["value"] as? String ?? item["name"] as? String else { return nil }
      return CompletionChoice(
        value: value,
        description: item["description"] as? String ?? "",
        insertValue: item["insertValue"] as? String,
        commitValue: item["commitValue"] as? String,
        appendSpace: item["appendSpace"] as? Bool ?? true,
        type: item["type"] as? String)
    }
    return CompletionResult(
      choices: choices, replaceLength: replaceLength,
      query: obj["query"] as? String ?? "", commandPath: obj["commandPath"] as? [String] ?? [])
  }

  private func ensureContext() -> JSContext? {
    if ready { return context }
    if failed { return nil }
    guard let path = Self.bundlePath,
      let source = try? String(contentsOfFile: path, encoding: .utf8)
    else {
      failed = true
      return nil
    }
    guard let ctx = JSContext() else {
      failed = true
      return nil
    }
    ctx.exceptionHandler = { _, _ in }
    installNativeBridge(ctx)
    ctx.evaluateScript(source)
    if ctx.objectForKeyedSubscript("__orbe_run")?.isUndefined ?? true {
      failed = true
      return nil
    }
    context = ctx
    ready = true
    return ctx
  }

  private func installNativeBridge(_ ctx: JSContext) {
    let exec: @convention(block) (String, String) -> String = { [weak self] command, cwd in
      self?.runShell(command, cwd: cwd) ?? ""
    }
    ctx.setObject(exec, forKeyedSubscript: "__orbe_exec" as NSString)

    let access: @convention(block) (String) -> Bool = { path in
      let fm = FileManager.default
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return false }
      return fm.isReadableFile(atPath: path)
    }
    ctx.setObject(access, forKeyedSubscript: "__orbe_access" as NSString)

    let readdir: @convention(block) (String) -> [[String: Any]] = { dir in
      let fm = FileManager.default
      guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
      return names.map { name in
        var isDir: ObjCBool = false
        let full = (dir as NSString).appendingPathComponent(name)
        let exists = fm.fileExists(atPath: full, isDirectory: &isDir)
        return ["name": name, "isDirectory": exists && isDir.boolValue]
      }
    }
    ctx.setObject(readdir, forKeyedSubscript: "__orbe_readdir" as NSString)

    ctx.setObject(NSHomeDirectory(), forKeyedSubscript: "__orbe_home" as NSString)
  }

  private func runShell(_ command: String, cwd: String) -> String {
    let key = cwd + "\u{0}" + command
    let now = Date()
    if let hit = execCache[key], now < hit.expires { return hit.value }
    pruneExecCache(now: now)

    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return cache(key, "") }
    let readFD = fds[0]
    let writeFD = fds[1]

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_adddup2(&actions, writeFD, 1)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addclose(&actions, readFD)
    posix_spawn_file_actions_addclose(&actions, writeFD)
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue {
      posix_spawn_file_actions_addchdir_np(&actions, cwd)
    }

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
    posix_spawnattr_setpgroup(&attr, 0)

    var env = ProcessInfo.processInfo.environment
    env["PATH"] = ShellPATH.shared.value()
    let cArgs = ["/bin/zsh", "-c", command].map { $0.withCString(strdup) } + [nil]
    let cEnv = env.map { "\($0.key)=\($0.value)".withCString(strdup) } + [nil]

    var pid: pid_t = 0
    let rc = posix_spawn(&pid, "/bin/zsh", &actions, &attr, cArgs, cEnv)

    posix_spawn_file_actions_destroy(&actions)
    posix_spawnattr_destroy(&attr)
    cArgs.forEach { free($0) }
    cEnv.forEach { free($0) }
    close(writeFD)
    guard rc == 0 else {
      close(readFD)
      return cache(key, "")
    }

    let box = DataBox()
    let sem = DispatchSemaphore(value: 0)
    let handle = FileHandle(fileDescriptor: readFD, closeOnDealloc: true)
    DispatchQueue.global(qos: .userInitiated).async {
      box.data = (try? handle.readToEnd()) ?? Data()
      sem.signal()
    }
    if sem.wait(timeout: .now() + execTimeout) == .timedOut {
      kill(-pid, SIGKILL)
      sem.wait()
      _ = waitpid(pid, nil, 0)
      return cache(key, "")
    }
    _ = waitpid(pid, nil, 0)
    return cache(key, String(data: box.data, encoding: .utf8) ?? "")
  }

  private func cache(_ key: String, _ value: String) -> String {
    execCache[key] = (value, Date().addingTimeInterval(execTTL))
    return value
  }

  private func pruneExecCache(now: Date) {
    execCache = execCache.filter { now < $0.value.expires }
  }
}

private final class DataBox: @unchecked Sendable {
  var data = Data()
}
