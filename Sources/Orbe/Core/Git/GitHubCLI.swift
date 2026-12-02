import Foundation

/// gh CLI で GitHub 実データを取得する可否。フォールバック 3 分岐（＋実データ）の分類。
enum GitHubAvailability: Equatable {
  /// gh 導入・認証済み。実データ取得可。
  case ready
  /// GitHub リポジトリだが gh が PATH に無い。
  case ghMissing
  /// gh はあるが認証情報を持っていない。
  case ghUnauthed
  /// 非 GitHub リポジトリ（origin が github.com でない）。gh には問い合わせない。
  case notGitHub
}

/// gh のサブプロセス口。`GitRunner` は `/usr/bin/git` 固定契約なので gh 用に別口を設ける。
/// gh の探索も子プロセスの PATH も `ShellPATH` の値 1 つで賄う（git と同じ PATH で動く）。
final class GitHubCLI {
  static let shared = GitHubCLI()

  /// probe と一覧取得のレーン。並行にするのは、issue と PR の一覧が互いを待たないため（一覧 1 本は
  /// ページを送り終えるまで数十秒スレッドを 1 本ふさぎうる）。同じ一覧の二重取得は呼び出し側の合流
  /// （`GitHubOpenLists`）が防ぐ。
  let queue = DispatchQueue(
    label: "dev.orbe.gh", qos: .userInitiated, attributes: .concurrent)
  /// ブランチ PR 取得のレーン。本数を `branchFetchConcurrency` で抑えるため、一覧取得（`queue`）とは
  /// 分ける（1 本あたり実測 0.75〜1.0 秒）。
  private let branchQueue = DispatchQueue(
    label: "dev.orbe.gh.branch", qos: .userInitiated, attributes: .concurrent)
  /// 1 回の発行で並べるレーンの本数。GitHub の secondary rate limit に配慮した控えめな値
  /// （worktree 11 本でも約 2.5 秒に収まる）。
  private static let branchFetchConcurrency = 4
  private let lock = DispatchQueue(label: "dev.orbe.gh.state")
  /// 見つかった gh の絶対パス。**見つからなかったことは覚えない**——起動直後のまだ痩せた PATH で
  /// 一度外した結果を焼くと、PATH が整った後も gh が永久に「未導入」のままになる。
  private var cachedGh: String?

  /// gh の 1 回の呼び出しの種類。時間上限が違う。
  enum Call {
    case read
    /// 書き込み。打ち切ると GitHub に届いたかが分からなくなるので、読みより長く待つ。
    case write
  }

  /// 呼び出しの種類ごとの時間上限（ネット待ちのハングを引きずらない）。open 一覧では 1 ページごとにかかる。
  private static let readTimeout: TimeInterval = 15
  private static let writeTimeout: TimeInterval = 60

  /// 時間上限と猶予の待ちを通す時計。
  private let clock: WaitClock

  init(clock: WaitClock = .wall) {
    self.clock = clock
  }

  /// 打ち切り後に EOF を待つ猶予。pipe の書き込み端を握る子孫がいると EOF は来ないことがあり、
  /// **無期限に待つと、待ちそのものが新しいハングになる**（`GitRunner.terminationGrace` と同じ規範）。
  private static let terminationGrace: TimeInterval = 2

  // MARK: - probe

  /// 認証情報の有無で判定する引数。`gh auth token` は keyring/config/`GH_TOKEN` を読むだけで
  /// ネットに触らない。`gh auth status` はトークンを GitHub API で検証するため、疎通不能を未認証と
  /// 誤判定する。未認証と読まれたリポジトリでは PR を確かめないまま「0 件」と読まれ、PR の有無に頼る
  /// 安全確認（worktree の掃除）が素通りする。
  /// `--hostname` は、以後の問い合わせと書き込みが名指しする github.com の認証を確かめる（default host が
  /// Enterprise の環境でも判定がずれない）。
  static let authProbeArguments = ["auth", "token", "--hostname", "github.com"]

  /// 取得可否を判定する。`isGitHub` が偽なら gh を見ずに `.notGitHub` を返す。origin で決める呼び出しは
  /// `GitRepo.originIsGitHub` の結果を、origin に依らない呼び出し（`defaultRepository`）は `true` を渡す。
  /// 見るのはローカルの事実（gh の有無・認証情報の有無）だけ。今 GitHub に届くかは probe の責務では
  /// なく、届かなければそれぞれの取得が失敗として返る。
  /// `gh auth token` の stdout はトークンそのものなので `status` しか読まない。
  func probe(cwd: String, isGitHub: Bool, completion: @escaping (GitHubAvailability) -> Void) {
    guard isGitHub else {
      completion(.notGitHub)
      return
    }
    queue.async {
      guard let gh = self.resolveGh() else {
        DispatchQueue.main.async { completion(.ghMissing) }
        return
      }
      let out = self.runSync(gh, Self.authProbeArguments, cwd: cwd)
      let state: GitHubAvailability = out.status == 0 ? .ready : .ghUnauthed
      DispatchQueue.main.async { completion(state) }
    }
  }

  // MARK: - 取得

  /// ブランチ名指しの PR 取得引数（open/closed を `--state all` の 1 往復で。作成日時の降順）。
  /// **直近 N 件の一覧窓は使わない**——古くにマージされた PR も、古くから開いたままの PR も、
  /// 窓から溢れると「merged チップが出ない」「レビュー中なのに安全確認を素通りする」という
  /// 取りこぼしになる。`--head` は remote 側でブランチが削除済み（`[gone]`）でも headRefName で
  /// PR を返す。
  ///
  /// `--limit 100` は gh が 1 往復で取れる上限。**往復コストは limit に依らない**（実測で 5／30／100
  /// が同じ）ので、ここを絞る動機が無い一方、絞ると `--head` に混ざる他人の fork の同名ブランチの PR
  /// （呼び出し側が head のリポジトリで落とす）で埋まって自分の PR が窓落ちしうる。上限まで取れば、
  /// このブランチ名の PR が 100 件を超えない限り窓落ちは起きない。
  ///
  /// `repository` を名指しすれば、そのリポジトリの PR を引く（`-R`）。nil なら gh が作業ディレクトリの remote から選ぶ
  /// リポジトリ。
  static func branchPRArguments(head: String, repository: GitHubRepoName? = nil) -> [String] {
    (repository.map { ["-R", "github.com/\($0.value)"] } ?? [])
      + [
        "pr", "list", "--state", "all", "--head", head, "--limit", "100", "--json",
        "number,headRefName,state,baseRefName,headRepository,headRepositoryOwner,url,createdAt",
      ]
  }

  /// 指定ブランチ群に紐づく PR（ブランチごとに open/closed 両方）。リポジトリは名指しせず、gh が作業ディレクトリの
  /// remote から選ぶ。worktree の掃除で「レビュー中か／マージ済みか／未マージのまま閉じられたか」を見る。
  ///
  /// **結果は head 単位で返し、失敗もその head に閉じる**（`.failure` = その head の取得失敗／
  /// `[]` = 該当なし）——1 本の失敗で全体を捨てると、取れた head の事実まで一緒に消える。
  /// `each` は head ごとに 1 回、メインで返る（`GitRunner` / `GitHubCLI` の共通契約）。
  func branchPullRequests(
    cwd: String, heads: [String],
    each: @escaping (String, Result<[GitHubBranchPR], GitHubFailure>) -> Void
  ) {
    branchPullRequests(
      cwd: cwd, queries: heads.map { GitHubBranchPRQuery(head: $0, repository: nil) }
    ) { query, fetched in each(query.head, fetched) }
  }

  /// 問い合わせ（ブランチ名と、名指しするリポジトリ）ごとの PR。ブランチの PR を引く段（`GitHubBranchPullRequestLookup`）が
  /// 使う。`each` は問い合わせごとに 1 回、メインで返る。
  ///
  /// ラウンドロビンで固定本数のレーンへ静的に配り、各レーンは自分の担当を直列に回す。セマフォで
  /// 待たせる形にすると queries の本数ぶんスレッドを塞ぐ（thread explosion）。
  func branchPullRequests(
    cwd: String, queries: [GitHubBranchPRQuery],
    each: @escaping (GitHubBranchPRQuery, Result<[GitHubBranchPR], GitHubFailure>) -> Void
  ) {
    let lanes = min(Self.branchFetchConcurrency, queries.count)
    guard lanes > 0 else { return }
    for lane in 0..<lanes {
      let mine = queries.enumerated().filter { $0.offset % lanes == lane }.map(\.element)
      branchQueue.async {
        guard let gh = self.resolveGh() else {
          DispatchQueue.main.async { for query in mine { each(query, .failure(.reason(""))) } }
          return
        }
        for query in mine {
          let decoded: Result<[GitHubBranchPR], GitHubFailure> = self.decodeSync(
            gh, Self.branchPRArguments(head: query.head, repository: query.repository), cwd: cwd)
          DispatchQueue.main.async { each(query, decoded) }
        }
      }
    }
  }

  /// リポジトリの正式名と、fork なら親の正式名を GitHub に問い合わせる（改名後の古い名前からも新しい名前が返る）。gh を
  /// 解決できないときも `.unverified`。メインで返る。
  func resolveRepository(
    cwd: String, name: GitHubRepoName,
    completion: @escaping (GitHubRepositoryResolution) -> Void
  ) {
    queue.async {
      let resolution =
        self.resolveGh().map { gh in
          Self.repositoryResolution(
            from: self.runSync(gh, Self.resolveRepositoryArguments(name), cwd: cwd).stdout)
        } ?? .unverified
      DispatchQueue.main.async { completion(resolution) }
    }
  }

  /// 正式名の問い合わせ引数。owner と name は `-f`（文字列のまま）で渡す——`-F` は数字だけの名前
  /// （`gabrielecirulli/2048`）を整数に変えて、GraphQL の型が合わず失敗し続ける。
  static func resolveRepositoryArguments(_ name: GitHubRepoName) -> [String] {
    [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=query($o:String!,$n:String!){repository(owner:$o,name:$n){nameWithOwner parent{nameWithOwner}}}",
      "-f", "o=\(name.owner)", "-f", "n=\(name.name)",
    ]
  }

  /// 正式名の問い合わせの出力を読む。gh は部分的なエラー（`NOT_FOUND` 等）でも非 0 で終わるので、
  /// 終了コードでなく JSON の `data.repository` で見分ける。正式名が無ければ、理由を問わず `.unverified`。
  static func repositoryResolution(from stdout: Data) -> GitHubRepositoryResolution {
    guard let response = try? JSONDecoder().decode(RepositoryResponse.self, from: stdout),
      let name = response.data?.repository?.nameWithOwner
    else { return .unverified }
    return .found(
      GitHubRepoName(nameWithOwner: name),
      parent: response.data?.repository?.parent.map {
        GitHubRepoName(nameWithOwner: $0.nameWithOwner)
      })
  }

  /// 1 回の問い合わせに載せる項目の上限。1 回を時間上限に収めるため。
  static let itemsPerQuery = 50

  /// 結び付いた項目の値を、番号で直接まとめて問い合わせる。`itemsPerQuery` ごとの問い合わせに分けて続けて
  /// 出し、1 回ごとに、その回の ID と答えを `batch` へメインで渡す（答えが nil = その回の失敗）。問い合わせ先は
  /// リポジトリ名で決まるので、作業ディレクトリはリポジトリに依らない。
  func items(_ ids: [GitHubItemID], batch: @escaping ([GitHubItemID], GitHubItemsBatch?) -> Void) {
    let ordered = ids.sorted { ($0.repo.value, $0.number) < ($1.repo.value, $1.number) }
    let chunks = stride(from: 0, to: ordered.count, by: Self.itemsPerQuery).map {
      Array(ordered[$0..<min($0 + Self.itemsPerQuery, ordered.count)])
    }
    guard !chunks.isEmpty else { return }
    queue.async {
      let gh = self.resolveGh()
      for chunk in chunks {
        let result = gh.flatMap { gh in
          GitHubItemQuery.batch(
            from: self.runSync(gh, GitHubItemQuery.arguments(chunk), cwd: NSHomeDirectory())
              .stdout, ids: chunk)
        }
        DispatchQueue.main.async { batch(chunk, result) }
      }
    }
  }

  /// 1 往復を同期で叩いてデコードする。`nil` = 取得失敗（非 0 終了・タイムアウト・デコード失敗）。
  /// ローカル変数だけを触るので、どのレーンから並行に呼んでも安全。
  func fetchSync<T: Decodable>(_ gh: String, _ args: [String], cwd: String, call: Call = .read)
    -> T?
  {
    try? decodeSync(gh, args, cwd: cwd, call: call).get()
  }

  /// 1 往復を同期で叩いてデコードする。0 以外の終了・時間切れ・起動の失敗は分類した失敗、読めない答えは `.reason("")`
  /// （理由が空の「それ以外」）。
  func decodeSync<T: Decodable>(
    _ gh: String, _ args: [String], cwd: String, call: Call = .read
  ) -> Result<T, GitHubFailure> {
    let out = runSync(gh, args, cwd: cwd, call: call)
    if let failure = out.failure { return .failure(failure) }
    guard let value = try? JSONDecoder().decode(T.self, from: out.stdout) else {
      return .failure(.reason(""))
    }
    return .success(value)
  }

  // MARK: - 実行基盤

  /// gh の 1 回の結果。成否は読む側が決める——GraphQL の問い合わせが一部だけ失敗すると、gh は 0 以外で終わるが、通った分の
  /// `data` は標準出力に載る。
  struct Output {
    let status: Int32
    let stdout: Data
    /// 0 以外の終了・時間切れ・起動の失敗を分類したもの。0 で終わったら nil。
    let failure: GitHubFailure?
    /// 要求が GitHub に反映されていないと確実に言える（gh を起動できなかったか、`GitHubFailure.provesUnapplied` が真）。
    /// 0 で終わったときと時間切れは偽。
    let provesUnapplied: Bool
  }

  /// gh を 1 回、同期で呼ぶ（呼び出し元のスレッドを塞ぐ）。gh を起動するのはこの関数だけ。`stdin` は標準入力へ渡す
  /// （argv に載せない本文など）。時間上限は `call` の種類で決まる。
  func runSync(
    _ executable: String, _ args: [String], cwd: String, call: Call = .read, stdin: Data? = nil
  ) -> Output {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
    process.environment = environment()

    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let input: Pipe? = stdin != nil ? Pipe() : nil
    if let input { process.standardInput = input }
    do {
      try process.run()
    } catch {
      return Output(
        status: -1, stdout: Data(), failure: .reason(error.localizedDescription),
        provesUnapplied: true)
    }
    // 標準入力は裏のスレッドで書く。このスレッドで書くと、gh が読まないまま pipe の容量（64KB）を超えたときに、時間上限の
    // 待ちに入る前に固まる（`GitRunner` と同じ）。
    if let input, let stdin {
      DispatchQueue.global(qos: .userInitiated).async {
        try? input.fileHandleForWriting.write(contentsOf: stdin)
        try? input.fileHandleForWriting.close()
      }
    }
    // stdout/stderr は別スレッドで並行に吸い出す（片方だけ読むと相手の pipe 満杯で相互デッドロック）。2 本とも読み終えたら
    // `drained` へ 1 回だけ合図する。待ちは、期限つきの 1 回の待ちになる（期限を数え直さない）。
    var outData = Data()
    var errData = Data()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      outData = (try? out.fileHandleForReading.readToEnd()) ?? Data()
      group.leave()
    }
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      errData = (try? err.fileHandleForReading.readToEnd()) ?? Data()
      group.leave()
    }
    let drained = DispatchSemaphore(value: 0)
    group.notify(queue: .global(qos: .userInitiated)) { drained.signal() }
    // ネット待ちのハングは時間上限で打ち切る（通常は terminate で pipe が EOF に達し読みも解ける）。
    // EOF が来るかは書き込み端を握る子孫次第なので、打ち切り後の読み終わり待ちも猶予で有界にする
    // ——ここを無期限にすると、打ち切ったのに返らないという新しいハングになる。
    let timeout =
      switch call {
      case .read: Self.readTimeout
      case .write: Self.writeTimeout
      }
    guard clock.sleep(on: drained, until: clock.now() + timeout) else {
      process.terminate()
      clock.sleep(on: drained, until: clock.now() + Self.terminationGrace)
      return Output(status: -1, stdout: Data(), failure: .timedOut, provesUnapplied: false)
    }
    process.waitUntilExit()
    let status = process.terminationStatus
    guard status != 0 else {
      return Output(status: status, stdout: outData, failure: nil, provesUnapplied: false)
    }
    let stderr = String(bytes: errData, encoding: .utf8) ?? ""
    return Output(
      status: status, stdout: outData,
      failure: GitHubFailure.of(status: status, stderr: stderr, stdout: outData),
      provesUnapplied: GitHubFailure.provesUnapplied(
        status: status, stderr: stderr, stdout: outData))
  }

  private func environment() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = ShellPATH.shared.value()
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["NO_COLOR"] = "1"
    // デバッグログはリクエストとレスポンスのボディを標準エラーに混ぜ、エラー文の文字列照合による判定（`GitHubFailure`）を誤らせる。
    env["GH_DEBUG"] = nil
    env["DEBUG"] = nil
    return env
  }

  /// gh の絶対パスを解決（子プロセスへ渡すのと同じ PATH 上を走査）。
  /// 見つかったときだけ覚え、見つからない間は毎回走査し直す（数回の `isExecutableFile`）。
  func resolveGh() -> String? {
    lock.sync {
      if let cached = cachedGh { return cached }
      let found = ShellPATH.shared.value().split(separator: ":").map(String.init)
        .map { ($0 as NSString).appendingPathComponent("gh") }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
      cachedGh = found
      return found
    }
  }
}

/// 正式名の問い合わせ（`repository(owner:name:){nameWithOwner parent{nameWithOwner}}`）の出力。
private struct RepositoryResponse: Decodable {
  struct Payload: Decodable { let repository: Repository? }
  struct Repository: Decodable {
    let nameWithOwner: String
    let parent: Parent?
  }
  struct Parent: Decodable { let nameWithOwner: String }
  let data: Payload?
}
