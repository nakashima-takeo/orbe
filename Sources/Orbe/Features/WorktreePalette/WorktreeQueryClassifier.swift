import Foundation

/// 検索欄に打った文字の種別。
enum WorktreeQueryKind: Equatable {
  case empty
  /// `#` の後が数字だけ（`#`・`#221`）。値は数字の部分（空もある）。作成の行を出さない。
  case number(String)
  /// 既存のブランチの名前と完全一致（ローカルブランチ名、またはリモートブランチの行が作るローカル名）。
  case existing(String)
  /// 新しいブランチの名前として作れる。
  case newBranch(String)
  /// 自然文（新しいブランチの名前として扱わない）。
  case naturalLanguage(String)
  /// まだ決まらない。呼び出し側は ↵ の実行を保留し、決まった時点で実行する。
  case undecided(UndecidedReason)

  enum UndecidedReason: Equatable {
    /// 作成行の規則がまだ無い（git の列挙が一度も着地していない）。
    case rules
    /// 今の入力がブランチ名として有効かの git の答えがまだ無い。
    case gitAnswer
    /// パレットを開いたときの `fetch --prune` の着地前（リモートに同じ名前が現れうる）。
    case remoteFetch
  }
}

/// 検索入力の分類（純関数）。字面だけで決まる段（`gitCheckName`）と、規則と git の答えで決まる段（`classify`）に
/// 分け、git に問うのは字面の段が名前を返した入力だけにする——番号・空白入り・非 ASCII の入力で打鍵ごとに git を
/// 往復しない。非 git の場所では作成の行が無いので呼ばない。
enum WorktreeQueryClassifier {
  /// git にブランチ名として有効かを問うべき名前（前後の空白を除いた入力）。字面だけで種別が決まる入力（空・番号・
  /// 空白を含む・非 ASCII を含む・`-` で始まる）は nil。
  static func gitCheckName(_ query: String) -> String? {
    let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, number(name) == nil, !isNaturalLanguage(name) else { return nil }
    return name
  }

  /// 上から順に決める。既存一致を自然文より先に見るのは、日本語名のブランチを正確に打ったときに既存のブランチへ
  /// 導くため。`gitAnswer` は `gitCheckName` の名前への答えで、今の入力への答えだけを使う。
  static func classify(
    _ query: String, rules: WorktreeNewBranchRules?, gitAnswer: (name: String, isValid: Bool)?
  ) -> WorktreeQueryKind {
    let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return .empty }
    if let digits = number(name) { return .number(digits) }
    guard let rules else { return .undecided(.rules) }
    if rules.takenNames.contains(name) { return .existing(name) }
    if isNaturalLanguage(name) { return .naturalLanguage(name) }
    guard let gitAnswer, gitAnswer.name == name else { return .undecided(.gitAnswer) }
    guard gitAnswer.isValid, rules.allows(name) else { return .naturalLanguage(name) }
    guard rules.remoteBranchesLanded else { return .undecided(.remoteFetch) }
    return .newBranch(name)
  }

  /// `#` の後が数字だけなら数字の部分。
  private static func number(_ name: String) -> String? {
    guard name.hasPrefix("#") else { return nil }
    let digits = name.dropFirst()
    return digits.allSatisfy { ("0"..."9").contains($0) } ? String(digits) : nil
  }

  private static func isNaturalLanguage(_ name: String) -> Bool {
    name.contains(where: \.isWhitespace) || !name.allSatisfy(\.isASCII) || name.hasPrefix("-")
  }
}
