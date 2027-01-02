import Foundation
import OrbeHostPosix
import OrbeTerminalCore
import OrbeTerminalWire

struct RunningShell {
  struct Unwritten {
    var bytes: ArraySlice<UInt8>
    let isReply: Bool
    // 主の画面と制御 API の入力、捨てずに書き終える入力には無い。
    var source: ViewerInput?
  }

  // 識別子を渡さない版が起動したシェルには無い。
  let id: String?
  let pty: Int32
  let pid: pid_t
  let startedAt: DispatchTime
  var unwritten: ArraySlice<Unwritten>
  var isStopping = false

  static func launch(_ launch: ShellLaunch, size: TerminalSize) throws(POSIXError) -> RunningShell {
    let hasNul =
      (launch.arguments + launch.environment).contains { $0.contains(0) }
      || launch.workingDirectory?.utf8.contains(0) == true
    guard !launch.arguments.isEmpty, !hasNul else { throw POSIXError(.EINVAL) }
    let id = UUID().uuidString
    let idAssignment = Array("\(AgentHookReport.shellIdVariable)=".utf8)
    let variables =
      launch.environment.filter { !$0.starts(with: idAssignment) } + [idAssignment + id.utf8]
    var size = winsize(size)
    var pty: Int32 = -1
    let startedAt = DispatchTime.now()
    let (pid, failure) = withCStrings(launch.arguments) { arguments in
      withCStrings(variables) { environment in
        (orbe_pty_spawn(&size, arguments, environment, launch.workingDirectory, &pty), errno)
      }
    }
    guard pid > 0 else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
    let input = Unwritten(bytes: launch.input[...], isReply: false)
    return RunningShell(
      id: id, pty: pty, pid: pid, startedAt: startedAt,
      unwritten: launch.input.isEmpty ? [] : [input])
  }

  private static func withCStrings<Result>(
    _ strings: [[UInt8]], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Result
  ) -> Result {
    let copies = strings.map { bytes in
      (bytes + [0]).withUnsafeBytes { strdup($0.bindMemory(to: CChar.self).baseAddress!) }
    }
    defer { copies.forEach { free($0) } }
    return body(copies + [nil])
  }
}

final class PtyProcess: @unchecked Sendable {
  private static let retryInterval = 0.01
  private static let hangUpIntervalLimit = 1.0
  private static let readSize = 64 * 1024
  private static let unwrittenReplyLimit = 1024 * 1024
  // Swift からは参照できない `_POSIX_VDISABLE` の値。
  private static let disabledCharacter: UInt8 = 0xFF

  private var shell: RunningShell
  private let queue: DispatchQueue
  private let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: readSize, alignment: 1)
  private let openSources = DispatchGroup()
  private var reader: DispatchSourceRead?
  private var writer: DispatchSourceWrite?
  private var watcher: DispatchSourceProcess?
  private var unwrittenReplySize: Int
  private var isHoldingWrites = false
  // シェルに書いた行が途中のとき、その続きを最後に書いた画面。
  private var unfinishedLineSource: ViewerInput?
  private var shellExit: ShellExit?
  private var onOutput: ((UnsafeRawBufferPointer) -> Void)?
  private var onRunningEnd: (() -> Void)?
  private var onExit: ((ShellExit) -> Void)?

  init(_ shell: RunningShell, queue: DispatchQueue) {
    self.shell = shell
    self.queue = queue
    unwrittenReplySize = shell.unwritten.reduce(0) { $0 + ($1.isReply ? $1.bytes.count : 0) }
    _ = fcntl(shell.pty, F_SETFL, fcntl(shell.pty, F_GETFL) | O_NONBLOCK)
  }

  deinit {
    buffer.deallocate()
  }

  func begin(
    onOutput: @escaping (UnsafeRawBufferPointer) -> Void,
    onRunningEnd: @escaping () -> Void,
    onExit: @escaping (ShellExit) -> Void
  ) {
    self.onOutput = onOutput
    self.onRunningEnd = onRunningEnd
    self.onExit = onExit
    flush()
    let reader = DispatchSource.makeReadSource(fileDescriptor: shell.pty, queue: queue)
    self.reader = reader
    observePty(reader) { [self] in readOutput() }
    let watcher = DispatchSource.makeProcessSource(
      identifier: shell.pid, eventMask: .exit, queue: queue)
    self.watcher = watcher
    watcher.setEventHandler { [self] in waitUntilReaped() }
    watcher.resume()
    if shell.isStopping { hangUp() }
  }

  var runningShell: RunningShell? { shellExit == nil ? shell : nil }

  var isRunning: Bool { shellExit == nil && !shell.isStopping }

  // どちらかの識別子が分からなければ、違うシェルとは言えない。
  func isOtherShell(_ id: String?) -> Bool {
    guard let id, let current = shell.id else { return false }
    return id != current
  }

  var isReadingPassword: Bool {
    guard let attributes else { return false }
    return attributes.c_lflag & tcflag_t(ICANON) != 0 && attributes.c_lflag & tcflag_t(ECHO) == 0
  }

  private var attributes: termios? {
    var attributes = termios()
    return shellExit == nil && tcgetattr(shell.pty, &attributes) == 0 ? attributes : nil
  }

  func resize(_ size: TerminalSize) {
    guard shellExit == nil else { return }
    var size = winsize(size)
    _ = ioctl(shell.pty, TIOCSWINSZ, &size)
  }

  func holdingWrites(_ body: () throws -> Void) rethrows {
    isHoldingWrites = true
    defer {
      isHoldingWrites = false
      if writer == nil { flush() }
    }
    try body()
  }

  func write(_ input: [UInt8], from source: ViewerInput? = nil) {
    if source?.isDiscarded != true { enqueue(input, isReply: false, from: source) }
  }

  // 離れた画面の貼り付けの続きは、もう届かない。
  func finish(_ source: ViewerInput) {
    let unwritten = shell.unwritten.filter { $0.source === source }.map(\.bytes)
    enqueue(source.ending(after: unwritten), isReply: false, from: source)
  }

  // 画面が離れた後も、書いていない入力には、届けた画面の記録が残る。
  var unwrittenSources: [ViewerInput] { shell.unwritten.compactMap(\.source) }

  func discardInput(of owner: String, attached: [ViewerInput]) {
    if isLineCut(byDiscardingInputOf: owner) { insert(lineErase, at: endOfWritten) }
    for source in unwrittenSources + attached where source.owner == owner && !source.isDiscarded {
      discard(source)
    }
    if writer == nil, !isHoldingWrites { flush() }
  }

  // 途中で切れた行を残すと、次の入力とつながって、誰も打っていない 1 行が実行される。
  private func isLineCut(byDiscardingInputOf owner: String) -> Bool {
    guard let source = unfinishedLineSource, source.owner == owner else { return false }
    return source.isPasting || shell.unwritten.contains { $0.source?.owner == owner }
  }

  private func discard(_ source: ViewerInput) {
    let position = shell.unwritten.firstIndex { $0.source === source }
    let ending = source.discard(position.map { shell.unwritten[$0].bytes } ?? [])
    let isLast = source === unfinishedLineSource
    insert(ending, at: isLast ? endOfWritten : position ?? shell.unwritten.endIndex)
    shell.unwritten.removeAll { $0.source === source }
  }

  // シェルに書いた分のすぐ後。書きかけの返事は、途中で切らない。
  private var endOfWritten: Int {
    shell.unwritten.firstIndex { !$0.isReply } ?? shell.unwritten.endIndex
  }

  private func insert(_ bytes: [UInt8], at position: Int) {
    guard shellExit == nil, !bytes.isEmpty else { return }
    shell.unwritten.insert(.init(bytes: bytes[...], isReply: false), at: position)
  }

  // 書く時点の端末の状態では決めない。行単位のときに溜まった入力を、シェルは、行単位をやめてから読む。
  private var lineErase: [UInt8] {
    guard let attributes else { return [] }
    let character = withUnsafeBytes(of: attributes.c_cc) { $0[Int(VKILL)] }
    return character == Self.disabledCharacter ? [] : [character]
  }

  func reply(_ reply: [UInt8]) {
    guard unwrittenReplySize + reply.count <= Self.unwrittenReplyLimit else { return }
    enqueue(reply, isReply: true)
  }

  func stop() {
    guard !shell.isStopping else { return }
    shell.isStopping = true
    onRunningEnd?()
    hangUp()
  }

  private func observePty(_ source: any DispatchSourceProtocol, _ handler: @escaping () -> Void) {
    openSources.enter()
    source.setEventHandler(handler: handler)
    source.setCancelHandler { [openSources] in openSources.leave() }
    source.resume()
  }

  // PTY の終わりは、受信の処理に任せる。ここで扱うと、シェルが終わる直前の報告より先に、終わりが届く。
  func readArrivedOutput() {
    if reader != nil { _ = passOutput() }
  }

  private func readOutput() {
    if passOutput() {
      reader?.cancel()
      reader = nil
      finishIfEnded()
    }
  }

  // PTY の終わりに着いたかを返す。
  private func passOutput() -> Bool {
    var count = 0
    var hasEnded = false
    while count < buffer.count {
      let result = read(shell.pty, buffer.baseAddress! + count, buffer.count - count)
      if result > 0 {
        count += result
      } else if result == 0 || errno != EINTR {
        hasEnded = result == 0 || errno != EAGAIN
        break
      }
    }
    if count > 0 { onOutput?(UnsafeRawBufferPointer(rebasing: buffer[..<count])) }
    return hasEnded
  }

  private func enqueue(_ bytes: [UInt8], isReply: Bool, from source: ViewerInput? = nil) {
    guard shellExit == nil, !bytes.isEmpty else { return }
    let isContinued = shell.unwritten.last.map { $0.isReply == isReply && $0.source == nil }
    if source == nil, isContinued == true {
      shell.unwritten[shell.unwritten.endIndex - 1].bytes += bytes
    } else {
      shell.unwritten.append(.init(bytes: bytes[...], isReply: isReply, source: source))
    }
    if isReply { unwrittenReplySize += bytes.count }
    if writer == nil, !isHoldingWrites { flush() }
  }

  private func flush() {
    while let next = shell.unwritten.first {
      let result = next.bytes.withUnsafeBytes { Darwin.write(shell.pty, $0.baseAddress, $0.count) }
      if result > 0 {
        removeWritten(result)
      } else if errno == EAGAIN {
        return waitUntilWritable()
      } else if errno != EINTR {
        break
      }
    }
    endWriting()
  }

  private func removeWritten(_ count: Int) {
    let first = shell.unwritten.startIndex
    let next = shell.unwritten[first]
    if next.isReply { unwrittenReplySize -= count }
    let written = next.bytes.prefix(count)
    next.source?.wrote(written, upToEnd: count == next.bytes.count)
    if !next.isReply { unfinishedLineSource = written.endsLine ? nil : next.source }
    shell.unwritten[first].bytes.removeFirst(count)
    if shell.unwritten[first].bytes.isEmpty { shell.unwritten.removeFirst() }
  }

  private func waitUntilWritable() {
    guard writer == nil else { return }
    let writer = DispatchSource.makeWriteSource(fileDescriptor: shell.pty, queue: queue)
    self.writer = writer
    observePty(writer) { [self] in flush() }
  }

  private func endWriting() {
    shell.unwritten = []
    unwrittenReplySize = 0
    writer?.cancel()
    writer = nil
  }

  private func hangUp(retryingAfter interval: TimeInterval = retryInterval) {
    guard shellExit == nil else { return }
    let group = getpgid(shell.pid)
    // setsid を呼ぶ前の子は、このプロセスと同じグループにいる。
    if group > 0, group != getpgrp() { killpg(group, SIGHUP) }
    reap()
    retry(after: interval) { [self] in
      hangUp(retryingAfter: min(interval * 2, Self.hangUpIntervalLimit))
    }
  }

  private func waitUntilReaped() {
    reap()
    retry(after: Self.retryInterval) { [self] in waitUntilReaped() }
  }

  private func retry(after interval: TimeInterval, _ body: @escaping @Sendable () -> Void) {
    guard shellExit == nil else { return }
    queue.asyncAfter(deadline: .now() + interval, execute: body)
  }

  private func reap() {
    var status: Int32 = 0
    guard shellExit == nil, waitpid(shell.pid, &status, WNOHANG) == shell.pid else { return }
    let runtime = DispatchTime.now().uptimeNanoseconds &- shell.startedAt.uptimeNanoseconds
    shellExit = ShellExit(
      status: .init(waitStatus: status), runtime: .nanoseconds(Int64(bitPattern: runtime)))
    onRunningEnd?()
    watcher?.cancel()
    watcher = nil
    endWriting()
    finishIfEnded()
  }

  private func finishIfEnded() {
    guard let shellExit, reader == nil else { return }
    openSources.notify(queue: queue) { [self] in
      close(shell.pty)
      onExit?(shellExit)
      onOutput = nil
      onRunningEnd = nil
      onExit = nil
    }
  }
}

extension ArraySlice<UInt8> {
  fileprivate var endsLine: Bool { last == UInt8(ascii: "\r") || last == UInt8(ascii: "\n") }
}

extension ShellExit.Status {
  fileprivate init(waitStatus: Int32) {
    let signal = waitStatus & 0x7f
    self = signal == 0 ? .code((waitStatus >> 8) & 0xff) : .signal(signal)
  }
}

extension winsize {
  fileprivate init(_ size: TerminalSize) {
    self.init(
      ws_row: size.rows, ws_col: size.columns,
      ws_xpixel: UInt16(clamping: UInt64(size.columns) * UInt64(size.cellWidth)),
      ws_ypixel: UInt16(clamping: UInt64(size.rows) * UInt64(size.cellHeight)))
  }
}
