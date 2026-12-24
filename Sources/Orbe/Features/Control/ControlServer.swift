import Darwin
import Foundation

/// 外部 → Orbe の制御チャネル（out-of-band）のトランスポート。
/// Unix domain socket 上で改行区切り JSON-RPC 2.0 を喋る。受信は背景キュー、
/// domain 操作は main へ hop する。MCP・orbe-report・`orb` CLI が共有する唯一の制御契約面。
final class ControlServer {
  nonisolated(unsafe) static let shared = ControlServer()

  weak var target: ControlTarget?
  /// ジョブ基盤（main でだけ触れる）。
  var jobs: JobRunner?

  private struct SocketID: Equatable {
    let dev: dev_t
    let ino: ino_t
  }

  let queue = DispatchQueue(label: "dev.orbe.control")
  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private var ownedSocketID: SocketID?
  private var connections: Set<Connection> = []
  /// イベント履歴と seq の所有者は queue。接続の有無に依らず seq は進む（start 前 / stop 後も積む）。
  private var history = EventHistory(capacity: EventHistory.retainedRecords)
  private(set) var socketPath = ""

  /// socketPath は StateDir から決定的に決まるため init で確定する（start より前に
  /// タブの env 注入が socketPath を読む——復元タブは WindowController.init 内 restore で
  /// mount され、AppDelegate の start() より前に走るため）。空なら制御 API 無効。
  private init() {
    guard let dir = StateDir.base() else { return }
    let path = dir.appendingPathComponent("control.sock").path
    // AF_UNIX の sun_path は 104 バイト上限。超えるなら諦める（汚い迂回はしない）。
    guard path.utf8.count < 104 else {
      NSLog("%@", "[control] socket path too long, control API disabled: \(path)")
      return
    }
    socketPath = path
  }

  /// ソケットを開いて待ち受け開始する。socketPath は workspaces.json と同じディレクトリ。
  func start(target: ControlTarget) {
    self.target = target
    guard !socketPath.isEmpty else { return }
    queue.async { self.openSocket() }
  }

  func stop() {
    target = nil
    jobs = nil
    queue.sync {
      acceptSource?.cancel()
      acceptSource = nil
      connections.forEach { $0.close() }
      connections.removeAll()
      // listener fd を閉じるのは source の cancel handler 1 箇所だけ（`Connection` と同じ規律）。
      // fd ベースの source は cancel handler での close が libdispatch の要求。
      listenFD = -1
      let owned = ownedSocketID
      ownedSocketID = nil
      unlinkOwnedSocket(owned)
    }
  }

  /// 状態変化イベントに seq を振って履歴へ積み、待機者へ配信する（任意スレッドから呼ばれ queue へ hop）。
  ///
  /// 順序保証: queue は FIFO なので、main の操作 A の後に積まれる応答 hop は A より前に emit された
  /// 全イベントを見た後に走る。A が引き起こす遷移がプロセス外の報告を経て届く経路（PTY 書込み →
  /// hook → report_agent → main → didSet → emit）では、そのイベントは必ず応答 hop より後に積まれる
  /// ——応答が刻む `latestSeq` は「A 以前の履歴位置」で、A の直後に queue で張った待機は A が
  /// 引き起こす遷移を取りこぼさない。逆に A 自身が main ブロック内で同期的に didSet → emit を撃つ
  /// 操作（`report_agent`）では emit が応答 hop より先に積まれ、応答の `seq` はその遷移を含む。
  func emit(_ event: ControlEvent) {
    queue.async {
      let record = self.history.append(event)
      for conn in self.connections { conn.deliver(record) }
    }
  }

  /// 応答時点の最新 seq（queue 上でのみ読む）。
  var latestSeq: Int {
    dispatchPrecondition(condition: .onQueue(queue))
    return history.latestSeq
  }

  /// `after` 以後の履歴を replay する（queue 上でのみ）。
  func replay(after: Int, where matches: (ControlEvent) -> Bool) -> EventHistory.Replay {
    dispatchPrecondition(condition: .onQueue(queue))
    return history.replay(after: after, where: matches)
  }

  // MARK: - ソケット（すべて queue 上）

  private func openSocket() {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    unlink(socketPath)  // 前回の残骸を掃除

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = socketPath.utf8CString
    withUnsafeMutablePointer(to: &addr.sun_path) { raw in
      raw.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
        pathBytes.withUnsafeBufferPointer { src in
          dst.update(from: src.baseAddress!, count: min(src.count, 104))
        }
      }
    }
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
    }
    guard bound == 0 else {
      Darwin.close(fd)
      return
    }
    let socketID = Self.socketFileID(at: socketPath)
    guard listen(fd, 8) == 0 else {
      Darwin.close(fd)
      unlinkOwnedSocket(socketID)
      return
    }
    ownedSocketID = socketID
    chmod(socketPath, 0o600)  // 所有ユーザーのみ（ディレクトリも 0700 相当）
    listenFD = fd

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.acceptOne() }
    source.setCancelHandler { Darwin.close(fd) }
    acceptSource = source
    source.resume()
  }

  private static func socketFileID(at path: String) -> SocketID? {
    var st = stat()
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { return nil }
    return SocketID(dev: st.st_dev, ino: st.st_ino)
  }

  private func unlinkOwnedSocket(_ expected: SocketID?) {
    guard let expected, !socketPath.isEmpty, Self.socketFileID(at: socketPath) == expected else {
      return
    }
    unlink(socketPath)
  }

  private func acceptOne() {
    let cfd = accept(listenFD, nil, nil)
    guard cfd >= 0 else { return }
    attach(fd: cfd)  // 既に queue 上なので直に呼ぶ（adopt は自 queue への sync になり詰まる）
  }

  /// 既に接続済みの fd を制御プレーンへ載せる（queue 外からの入口）。本番は listener の accept が
  /// queue 上で `attach` を直に呼ぶので、この口を使うのは socketpair を繋ぐテストだけ。生の fd を受け取るので
  /// 所有権の移譲はこの呼びで確定させる——`async` にすると「戻ったが所有権はまだ移っていない」
  /// 窓が開き、そこで呼び出し側が閉じると再利用された fd 番号が制御プレーンに載る。
  func adopt(fd: Int32) {
    // queue 上から呼ぶと自 queue への sync で即 deadlock する。この規律は規約に頼らず
    // ここで落とす——deadlock は「固まった」としか見えず、制御プレーン全体（accept・
    // 他接続・event 配信・timeout）が同時に止まるので原因に辿り着けない。trap なら
    // 違反した呼び出し元がその場でスタックに出る。
    dispatchPrecondition(condition: .notOnQueue(queue))
    queue.sync { attach(fd: fd) }
  }

  /// 非ブロッキング化・Connection 生成・登録・受信開始。
  /// Connection は必ずこの queue で作る——`handle` が respond をこの queue へ hop するため、
  /// 別 queue で作ると受信と送信が Connection の内部状態（出力バッファ・fd・writeSource）を
  /// 跨いで触ることになる。その規律を次行で強制する（`acceptOne` は queue 上なので直に、
  /// queue 外からは `adopt` 経由で入る、という非対称の受け側）。
  private func attach(fd: Int32) {
    dispatchPrecondition(condition: .onQueue(queue))
    // 非ブロッキング化。詰まった 1 接続の write/read を全体から隔離し head-of-line blocking を断つ。
    // 失敗した fd はブロッキングのままなので制御プレーンへ入れず捨てる（詰まると共有 queue を凍結させる）。
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      return
    }
    let conn = Connection(fd: fd, server: self, queue: queue)
    connections.insert(conn)
    conn.resume()
  }

  func remove(_ conn: Connection) {
    connections.remove(conn)
  }

  // MARK: - ルーティング（queue 上で 1 行受信ごとに）

  /// 1 行の要求を動詞の表で振り分ける。method を表で引き（無ければ -32601）、封筒の鍵・params の形・引数の知らない鍵を
  /// 照らしてから、行から作った読み手を動詞の応え方どおりにハンドラへ渡す。無応答の動詞は、断るべき要求を何もせずに捨てる。
  func handle(line: Data, from conn: Connection) {
    // 読めない行を黙って捨てない。クライアント（`orb` / MCP ブリッジ）は 1 行応答を待って
    // 読むので、無応答で return するとそのままハングになる。JSON-RPC 2.0 どおり 2 コードへ割る
    // ——「JSON テキストとして読めない」と「JSON だがリクエストオブジェクトでない」は別の失敗で、
    // 配列を送ったことを parse error と呼ぶのは嘘になる。
    guard let value = try? JSONSerialization.jsonObject(with: line) else {
      conn.respond(id: nil, result: .failure(ControlError(code: -32700, message: "parse error")))
      return
    }
    guard let obj = value as? [String: Any], let method = obj["method"] as? String else {
      // id は取れれば返す（配列には無い。最上位スカラは前段の -32700 に落ちてここへ来ない）。
      // guard で束ねた obj は else 節から見えないので、id を拾うのにここで再キャストする。
      conn.respond(
        id: (value as? [String: Any])?["id"],
        result: .failure(ControlError(code: -32600, message: "invalid request")))
      return
    }
    let id = obj["id"]
    guard let verb = Self.verbs[method] else {
      conn.respond(
        id: id,
        result: .failure(ControlError(code: -32601, message: "method not found: \(method)")))
      return
    }
    let params: ControlParams
    do throws(ControlError) {
      params = try ControlParams(request: obj, line: line, accepting: verb.params)
    } catch {
      if case .silent = verb.reply { return }
      conn.respond(id: id, result: .failure(error))
      return
    }
    switch verb.reply {
    case .window(let handler):
      DispatchQueue.main.async {
        let result = self.onWindow { target in
          Result { () throws(ControlError) in try handler(target, params) }.flatMap { $0 }
        }
        self.queue.async { conn.respond(id: id, result: result) }
      }
    case .connection(let handler):
      handler(self)(id, params, conn)
    case .jobs(let missing, let handler):
      withJobs(id: id, conn: conn, missing: missing) { try handler($0, params) }
    case .silent(let handler):
      handler(self)(params)
    }
  }

  /// ウィンドウがあれば body を実行し、無ければ -32000 "no window"（main でのみ呼ぶ）。
  func onWindow<T>(_ body: (ControlTarget) -> Result<T, ControlError>) -> Result<T, ControlError> {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let target else { return .failure(ControlError(code: -32000, message: "no window")) }
    return body(target)
  }

  // MARK: - workspace とタブの一覧・新しいタブ

  static func listWorkspaces(_ target: ControlTarget, _: ControlParams) -> Result<
    Any, ControlError
  > {
    .success(["workspaces": target.controlListWorkspaces()])
  }

  static func listTabs(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlListTabs(workspaceId: try p.optionalWorkspaceId()).map { ["tabs": $0] }
  }

  static func listAgents(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlListAgents(workspaceId: try p.optionalWorkspaceId()).map { ["agents": $0] }
  }

  /// `select` は省略で選ぶ。
  static func spawn(_ target: ControlTarget, _ p: ControlParams) throws(ControlError) -> Result<
    Any, ControlError
  > {
    let selects = try p.optionalBool("select") ?? true
    let workspaceId = try p.optionalWorkspaceId()
    let cwd = try p.optionalAbsolutePath("cwd")
    let command = try p.optionalString("command")
    return target.controlSpawn(
      workspaceId: workspaceId, cwd: cwd, command: command, selects: selects
    ).map { ["tabId": $0] }
  }

  static func activateWorkspace(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    guard let r = target.controlActivateWorkspace(workspaceId: try p.workspaceId()) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    return .success(["activeWorkspaceId": r.activeWorkspaceId.uuidString, "tabIds": r.tabIds])
  }

  // MARK: - シェルの補完

  static let notATerminalTab = ControlError(code: -32000, message: "tab is not a terminal")
  static let applicationTerminating = ControlError(
    code: -32000, message: "application is terminating")

  /// `completion_update`（無応答）。タブ・文・カーソルが揃って読めた端末タブにだけ写す。
  func completionUpdate(params p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId"), let buffer = try? p.optionalString("buffer"),
      let cursor = try? p.optionalInt("cursor")
    else { return }
    DispatchQueue.main.async {
      self.target?.controlResolveTab(tabId)?.terminalBody?.surface.completionUpdate(
        buffer: buffer, cursor: cursor)
    }
  }

  /// `completion_end`（無応答）。端末タブにだけ写す。
  func completionEnd(params p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId") else { return }
    DispatchQueue.main.async {
      self.target?.controlResolveTab(tabId)?.terminalBody?.surface.completionEnd()
    }
  }

  /// `completion_accept`。ウィンドウを問わず、タブが解けなければ -32004、端末タブでなければ -32000。
  func completionAccept(id: Any?, params p: ControlParams, conn: Connection) {
    let tabId: Int?
    let advance: Bool
    do throws(ControlError) {
      tabId = try p.optionalInt("tabId")
      advance = try p.optionalBool("advance") ?? true
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    DispatchQueue.main.async {
      let result: Result<Any, ControlError>
      if let tab = tabId.flatMap({ self.target?.controlResolveTab($0) }) {
        if let terminal = tab.terminalBody {
          let applied = terminal.surface.completionAccept(advance: advance)
          result = .success(
            applied.map { ["buffer": $0.buffer, "cursor": $0.cursor] } ?? ["buffer": NSNull()])
        } else {
          result = .failure(Self.notATerminalTab)
        }
      } else {
        result = .failure(ControlError(code: -32004, message: "tab not found"))
      }
      self.queue.async { conn.respond(id: id, result: result) }
    }
  }
}
