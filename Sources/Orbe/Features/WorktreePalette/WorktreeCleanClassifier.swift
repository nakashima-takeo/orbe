import Foundation

/// worktree を「安全に消せる／理由を確認してから／消せない」の 3 群へ振り分ける純粋関数。
///
/// **「要らないの推定」と「消して安全か」は別のレイヤ**として別々に評価する。推定はどれか 1 つ立てば
/// 足り、安全確認は 1 つでも落ちれば safe に入らない——初期チェックに入る行は必ず全確認を通っている。
enum WorktreeCleanClassifier {

  /// 分類の入力（各レーンが別々に着地するので、揃った順に埋めて渡す）。
  struct Input {
    var worktrees: [GitWorktree] = []
    var localBranches: [GitBranch] = []
    /// worktree のブランチ（ローカル名）→ ブランチ名指しの PR 取得（`--state all --head <branch>`）の
    /// 状態。open / closed の両方の事実がここから決まる——一覧の窓（直近 N 件）に頼ると、窓落ちした
    /// PR のぶんだけ「merged チップが出ない」「レビュー中なのに安全確認を素通りする」が起きる。
    /// 中身は入口（provider）で worktree の ref（台帳）と head が等しい PR に絞られて届き、gh の並び
    /// （作成日時の降順）を保つ——先頭一致＝最新の PR。**取得はブランチ単位で着地する**ので、状態も
    /// ブランチ単位で持つ（1 本の失敗を全体へ波及させない）。
    var branchPRStates: [String: BranchPRState] = [:]
    /// path → 分類レーンの実測。無い worktree は「判定できなかった」として扱う。
    var probes: [String: WorktreeCleanProbe] = [:]
    /// 行の判断に要る実測（status・取り込み判定・停止中の操作）の着地をまだ待っている path（未発行を
    /// 含む）。この行は「必要な事実が揃っていない」ので選べない。
    var probingPaths: Set<String> = []
    var occupancies: [WorktreeOccupancy] = []
  }

  /// 各レーンから届いた事実を 1 worktree ぶんずつ突き合わせて行に落とす（レーンをまたぐ組み立ての SSOT）。
  static func rows(_ input: Input) -> [CleanRow] {
    let occupancy = occupancies(
      worktreePaths: input.worktrees.map(\.path), from: input.occupancies)
    let branchByName = Dictionary(
      input.localBranches.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    return classify(
      input.worktrees.map { worktree in
        let probe = input.probes[worktree.path]
        let local = worktree.branch.flatMap { branchByName[$0] }
        // detached（branch == nil）は PR の head になり得ないので確認対象が無い＝確かめて 0 件。
        // 状態の無いブランチは安全側（まだ確かめていない）に倒す。
        let prState: BranchPRState =
          worktree.branch.map { input.branchPRStates[$0] ?? .fetching } ?? .loaded([])
        // 取得中／失敗のブランチでは PR を 1 つも事実にしない——知らないことを語らせない。
        let prs: [GitHubBranchPR]
        switch prState {
        case .loaded(let loaded): prs = loaded
        case .fetching, .failed: prs = []
        }
        let picked = WorktreeBranchPullRequests(prs)
        let openPR: CleanOpenPR
        switch prState {
        case .fetching: openPR = .pending
        case .failed: openPR = .unverified
        case .loaded: openPR = picked.open.map { .open($0.number) } ?? CleanOpenPR.none
        }
        return WorktreeCleanFacts(
          path: worktree.path, branch: worktree.branch, head: worktree.head,
          isMain: worktree.isMain, isPrunable: worktree.isPrunable,
          lockReason: worktree.lockReason, upstream: local?.upstream?.short,
          track: local?.upstream?.track,
          closedPR: picked.settled.map {
            WorktreeCleanPR(number: $0.number, isMerged: $0.state == "MERGED", base: $0.baseRefName)
          },
          openPR: openPR,
          status: probe?.status, containment: probe?.containment,
          operation: probe?.operation ?? .unknown, submoduleCommits: probe?.submoduleCommits,
          unreferencedCommits: probe?.unreferencedCommits, occupancy: occupancy[worktree.path],
          isProbing: input.probingPaths.contains(worktree.path))
      })
  }

  /// gh ヒント由来の追加比較先（path → `["origin/<base>"]`）。証明はローカルなので、
  /// `origin/<base>` がローカルに実在し（`remoteBranchNames`）、既定のローカル名と異なる場合だけ足す
  /// ——嘘・欠損の base は入口で落ち、残っても cherry の不成立で確認群のままに倒れる。
  /// PR の選択は `rows()` と同じ `WorktreeBranchPullRequests` を通る（最新の非 OPEN が MERGED のときだけ）。
  /// 対象は main worktree 以外・ブランチのある worktree（detached は PR の head になり得ない）。
  static func extraContainmentTargets(
    worktrees: [GitWorktree], branchPullRequests: [String: [GitHubBranchPR]],
    remoteBranchNames: Set<String>, defaultBranch: String
  ) -> [String: [String]] {
    let defaultLocal = label(defaultBranch)
    var out: [String: [String]] = [:]
    for worktree in worktrees where !worktree.isMain {
      guard let branch = worktree.branch,
        let pr = branchPullRequests[branch].flatMap({ WorktreeBranchPullRequests($0).settled }),
        pr.state == "MERGED",
        pr.baseRefName != defaultLocal, remoteBranchNames.contains("origin/\(pr.baseRefName)")
      else { continue }
      out[worktree.path] = ["origin/\(pr.baseRefName)"]
    }
    return out
  }

  /// 群順（safe → caution → inUse）に並べた行を返す。群内は入力順。
  static func classify(_ facts: [WorktreeCleanFacts]) -> [CleanRow] {
    let rows = facts.map { row($0) }
    return [CleanGroup.safe, .caution, .inUse].flatMap { group in
      rows.filter { $0.group == group }
    }
  }

  /// safe 群の件数（左レールの `掃除` の件数）。
  static func candidateCount(_ rows: [CleanRow]) -> Int {
    rows.filter { $0.group == .safe }.count
  }

  // MARK: - 2 レイヤ

  /// 削除候補としての推定。どれか 1 つでも立てば「推定あり」。
  private static func hasHint(_ f: WorktreeCleanFacts) -> Bool {
    f.isGone || f.closedPR?.isMerged == true || f.isPrunable
  }

  /// 消えて困るものが無いことの直接確認。**すべて**通ってはじめて safe。
  /// 実体が無い（prunable）ときは「ディスク上に失うものが無い」ので、作業ツリー側の 4 項目
  /// （status・停止中の操作・submodule のコミット・HEAD だけが指すコミット）は自動的に満たす。
  ///
  /// **open PR のある行は safe に入れない。** 安全群はブランチ削除が無条件になる群だが、
  /// レビュー中のブランチの既定は「残す」——初期チェック済みで並べると、確認の機会が無いまま
  /// レビュー中のブランチが消える。ここを開けておくと「安全の根拠を隠したまま黄の警告だけを出す
  /// 安全行」も作れてしまう（安全群に loss の語が 1 つも立たないことが、この 1 行で決まる）。
  /// **通るのは「確かめて open PR が無い」（`.none`）だけ**——取得中（`.pending`）も取得失敗
  /// （`.unverified`）も、レビュー中でないことを確かめていないので落とす。
  private static func passesSafety(_ f: WorktreeCleanFacts) -> Bool {
    guard !f.isMain, f.occupancy == nil, f.lockReason == nil, f.openPR == .none else {
      return false
    }
    guard f.isPrunable || f.status?.isClean == true else { return false }
    // **status が clean でも rebase 途中の worktree は safe に入れない。** コンフリクトの無い停止点では
    // status が空になりうるので、status だけを見ていると初期チェック済みのまま消える。
    guard f.isPrunable || f.operation == .none else { return false }
    guard f.isPrunable || f.submoduleCommits == 0 else { return false }
    guard f.isPrunable || f.unreferencedCommits == 0 else { return false }
    return isContained(f.containment)
  }

  /// コミットが世界に残ることの証明が立っているか（到達性または比較先への patch 等価）。
  /// nil（判定できなかった）と `.unmerged` はどちらも false——分からないものを安全と読まない。
  private static func isContained(_ containment: GitBranchContainment?) -> Bool {
    switch containment {
    case .reachable, .patchEquivalent: return true
    case .unmerged, nil: return false
    }
  }

  private static func group(_ f: WorktreeCleanFacts) -> CleanGroup {
    if f.isMain || f.occupancy != nil { return .inUse }
    return hasHint(f) && passesSafety(f) ? .safe : .caution
  }

  // MARK: - 行の組み立て

  /// 行の語彙 4 本（3 軸＋判定不能）。`cluster` へまとめて渡すための束。
  private struct AxisSet {
    let a: [CleanChip]
    let b: [CleanChip]
    let c: [CleanChip]
    let unverified: [CleanChip]
    var vocabulary: [CleanChip] { a + b + c + unverified }
  }

  private static func row(_ f: WorktreeCleanFacts) -> CleanRow {
    let group = group(f)
    let axes = AxisSet(
      a: axisA(f, group), b: group == .inUse ? [] : axisB(f), c: axisC(f),
      unverified: unverified(f, group))
    let vocabulary = axes.vocabulary
    let lossNotes = vocabulary.filter(\.isLoss)
    let cluster = self.cluster(f, group, axes)
    return CleanRow(
      id: f.path, name: (f.path as NSString).lastPathComponent,
      meta: f.branch ?? abbreviate(f.path), branch: f.branch, head: f.head,
      submoduleCommits: f.submoduleCommits, unreferencedCommits: f.unreferencedCommits,
      group: group,
      // 選択の対象外である `inUse` 行では値は問われない（そこは群そのものが選べなさを語る）。
      isReady: !f.isProbing && f.openPR != .pending,
      vocabulary: vocabulary, chips: cluster.chips, lossNotes: lossNotes,
      overflowNotes: cluster.overflow.filter { !lossNotes.contains($0) },
      deletesBranchImplicitly: group == .safe && !f.isPrunable && f.branch != nil)
  }

  /// 右クラスタと、そこへ載らなかったピル候補。
  ///
  /// **上限の 2 枚はまず各軸の 1 枚目に配る**（軸をまたぐ事実を片方に潰させない）。3 軸が競合したら
  /// loss を優先して 2 枚へ切り詰め、**逆に黙っている軸があって枠が余ったら、残りの語で埋める**——
  /// 「最大 2 枚」は「軸ごとに 1 枚まで」ではないので、軸A が何も名乗らない行では軸B が 2 枚出る。
  /// 枠を空けたまま候補を捨てると、安全行が安全の根拠を 1 つしか出さないまま黙る。
  ///
  /// **切り詰めた候補は捨てずに返す**——受け皿を損失の内訳と兼ねると、`locked` のように損失では
  /// ない語がどこにも出なくなる。素文字（軸C の使用状況）は上限の外なのでピルの後にそのまま続く。
  private static func cluster(
    _ f: WorktreeCleanFacts, _ group: CleanGroup, _ axes: AxisSet
  ) -> (chips: [CleanChip], overflow: [CleanChip]) {
    // merged PR チップが立つ行では `.mergedInto`（PR のマージ先と違う相手のもの。同じ相手なら軸B が
    // 名乗らない）はピル枠を争わず下部プレビュー（overflow）へ降りる——「PR #N merged → base」と同じ
    // 「merged」を枠に 2 枚並べない。空いた枠は次の事実（[gone] 等）が rest から埋める。
    //
    // **降ろすのは `.mergedInto` だけ。** 軸B の他の語は「merged」を名乗らないので PR チップと
    // 重複せず、枠を争ったまま残る。
    let hasMergedPR = axes.b.contains {
      if case .mergedPR = $0 { return true }
      return false
    }
    let demoted =
      hasMergedPR
      ? axes.b.filter {
        if case .mergedInto = $0 { return true }
        return false
      } : []
    let candidates = [axes.a, axes.b.filter { !demoted.contains($0) }, axes.c, axes.unverified]
      .map { $0.filter(\.isPill) }
    let heads = candidates.compactMap(\.first)
    let rest = candidates.flatMap { $0.dropFirst() }
    var pills = heads
    if pills.count > 2 {
      pills = Array(
        (pills.filter { $0.tone == .loss } + pills.filter { $0.tone != .loss }).prefix(2))
    } else if pills.count < 2 {
      pills += rest.prefix(2 - pills.count)
    }
    let plains = axes.a.filter { !$0.isPill } + axes.c.filter { !$0.isPill }
    return (pills + plains, (heads + rest + demoted).filter { !pills.contains($0) })
  }

  /// 軸A（消すと何を失うか）。優先順位は `進行中 > 未コミット > untracked > submodule のコミット > prunable`。
  /// **失うものが無い行は何も名乗らない**——安全群に居ること自体が「消えて困るものが無い」を
  /// 語っており、行で繰り返すと群の中では冗長になる。
  private static func axisA(_ f: WorktreeCleanFacts, _ group: CleanGroup) -> [CleanChip] {
    guard group != .inUse else { return [] }
    var out: [CleanChip] = []
    if !f.isPrunable, case .inProgress(let operation) = f.operation {
      out.append(.inProgress(operation))
    }
    if !f.isPrunable, let status = f.status {
      if status.modified > 0 { out.append(.uncommitted(status.modified)) }
      if status.untracked > 0 { out.append(.untracked(status.untracked)) }
    }
    if !f.isPrunable, let count = f.submoduleCommits, count > 0 {
      out.append(.submoduleCommits(count))
    }
    if f.isPrunable { out.append(.prunable) }
    return out
  }

  /// 軸B（消すと世界に残るか）。優先順位は**損失を隠さない順**。
  /// detached（`branch == nil`）は行き先そのものが無いので、独自コミットのほかは何も名乗らない。
  ///
  /// `未 push · ローカルのみ` と `remote +N` は**「そのコミットがどこにも残らない」という主張**なので、
  /// コミットが世界に残ると確認済み（`isContained`）の行では言わない——remote-tracking ref から
  /// 到達可能か、比較先に patch 等価で在り、失うものが無い。判定ができなかった行
  /// （`nil`）では言い切れないので、従来どおり損失として名乗る。
  ///
  /// 取り込みの語は証明の種類で出し分ける: `.patchEquivalent` と tip を含む比較先のある
  /// `.reachable` は「merged → \<実マージ先\>」が真の主張なので名乗る。`.reachable(mergedInto: nil)`
  /// は単に完全 push 済みで未マージでも立つため「merged」を名乗らせず、コミットが remote 上に
  /// 在ることだけを主張する `.onRemote` を出す（語が主張として偽になるなら、色を弱めるのではなく
  /// 言わない）。
  ///
  /// `.onRemote` は**マージ済みの行では出さない**——マージされていれば remote に在ることは含意され、
  /// 含意される語を重ねると読む側の判断材料が増えないまま行が混む。結果として
  /// `merged → \<X\>` ／ `リモート反映済み` ／ `未 push · ローカルのみ` は排他になる。同じ理由で、
  /// merged PR のマージ先と同じ相手の `merged → \<X\>` も名乗らない（違う相手なら別の事実なので名乗る）。
  private static func axisB(_ f: WorktreeCleanFacts) -> [CleanChip] {
    var ownCommits = f.isPrunable ? 0 : f.unreferencedCommits ?? 0
    if f.branch != nil, case .unmerged(let count) = f.containment { ownCommits += count }
    var out: [CleanChip] = ownCommits > 0 ? [.ownCommits(ownCommits)] : []
    guard f.branch != nil else { return out }
    let contained = isContained(f.containment)
    // 「remote 上にコミットが存在する」という事実。到達性が証明できたか、upstream があって
    // track が空（＝upstream と一致）のどちらか。
    var isOnRemote = f.upstream != nil && f.track == nil
    var isMerged = false
    var mergedPRBase: String?
    // 確かめて居ると分かった PR だけを名乗る（`.pending` / `.unverified` は知らないことを語らない）。
    if case .open(let number) = f.openPR { out.append(.openPR(number)) }
    if f.upstream == nil, !contained { out.append(.unpushed) }
    if let ahead = ahead(f.track), ahead > 0, !contained { out.append(.remoteAhead(ahead)) }
    if let pr = f.closedPR, pr.isMerged {
      out.append(.mergedPR(pr.number, base: pr.base))
      mergedPRBase = pr.base
      isMerged = true
    }
    switch f.containment {
    case .patchEquivalent(let target), .reachable(mergedInto: .some(let target)):
      if label(target) != mergedPRBase { out.append(.mergedInto(label(target))) }
      isMerged = true
    case .reachable(mergedInto: nil):
      isOnRemote = true
    case .unmerged, nil:
      break
    }
    if isOnRemote, !isMerged { out.append(.onRemote) }
    if f.isGone { out.append(.gone) }
    return out
  }

  /// 安全確認に使う事実を確かめられなかったことの可視化（確認群限定。inUse は probe 自体を省く行で、
  /// safe は全確認済みの含意）。分類は変えない——判定不能を安全と読まない契約は分類側が持つ。
  private static func unverified(_ f: WorktreeCleanFacts, _ group: CleanGroup) -> [CleanChip] {
    // **未着地は「確かめられなかった」ではない。** 実測（`probe`）は差分発行が全量発行より先に
    // 着地した回に部分辞書として届くので、まだ撃った分が返っていない行の `status` / `containment`
    // も nil になる。そこを失敗と読むと、行頭の回転グリフ（まだ動いている）とチップ（取得に
    // 失敗した）が同じ行で食い違う。取得中を語るのは行頭 1 箇所——PR 軸の `.pending` と同じ規則。
    guard group == .caution, !f.isProbing else { return [] }
    // prunable は作業ツリー側（status・停止中の操作）を意図的に問わない（失うものが無く、
    // 確認の対象ですらない）。取り込み判定は detached も oid で問うので branch の有無を問わない。
    // PR 取得の失敗もここが受ける——「情報取得に失敗」はまさにこの意味で、語を増やす理由が無い。
    let status = !f.isPrunable && f.status == nil
    let operation = !f.isPrunable && f.operation == .unknown
    let submoduleCommits = !f.isPrunable && f.submoduleCommits == nil
    let unreferencedCommits = !f.isPrunable && f.unreferencedCommits == nil
    let containment = f.containment == nil
    let pullRequest = f.openPR == .unverified
    guard
      status || operation || submoduleCommits || unreferencedCommits || containment || pullRequest
    else { return [] }
    return [.unverified]
  }

  /// remote 追跡名からローカル名を取る（先頭の `origin/` を落とす。verdict は渡された名前そのままを
  /// 運ぶ）。**表示にも既定名の突き合わせにも使う**——gh の `baseRefName` は常に prefix 無しなので、
  /// 比較先候補が既定と同じかを見るときも同じ正規化を通す。
  private static func label(_ target: String) -> String {
    let prefix = "origin/"
    guard target.hasPrefix(prefix) else { return target }
    return String(target.dropFirst(prefix.count))
  }

  /// 軸C（使用状況）。`locked` を除いて素文字で、群の移動そのものが「使用中」を表す。
  private static func axisC(_ f: WorktreeCleanFacts) -> [CleanChip] {
    var out: [CleanChip] = []
    if f.lockReason != nil { out.append(.locked) }
    // main worktree は常に削除不可という 1 つの事実で言い切る（占有を重ねて言わない）。
    if f.isMain { return out + [.mainWorktree] }
    switch f.occupancy {
    case .tab(cwd: _, agentState: "working"): out.append(.agentWorking)
    case .tab(cwd: _, agentState: "waiting"): out.append(.agentWaiting)
    case .tab: out.append(.tabOpen)
    case .unsavedDocument: out.append(.unsavedDocument)
    case .job: out.append(.usedByJob)
    case nil: break
    }
    return out
  }

  /// upstream より先行している件数（`[gone]`・同期済みは nil）。
  private static func ahead(_ track: GitUpstreamTrack?) -> Int? {
    guard case .counts(let ahead, _) = track else { return nil }
    return ahead
  }

  private static func abbreviate(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
  }

  // MARK: - 占有

  /// worktree のパス → 中にある占有（規則は `WorktreeTabAssignment.contained`）。1 つの worktree に複数あれば
  /// `WorktreeTabAssignment.foremost` で代表を 1 つ選ぶ。
  static func occupancies(worktreePaths: [String], from all: [WorktreeOccupancy])
    -> [String: WorktreeOccupancy]
  {
    WorktreeTabAssignment.contained(all, path: \.path, in: worktreePaths)
      .compactMapValues { WorktreeTabAssignment.foremost($0, state: \.agentState) }
  }
}
