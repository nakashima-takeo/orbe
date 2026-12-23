import Foundation
import OrbeEditorCore

/// 文書の場所を替える。Orbe の改名では、ディスクの操作の前に何が動くかを答え（`plan`）、操作の後に文書の場所を替える
/// （`apply`・`settleDiffs`）。何が動くかを前に決めるのは、文書のパスをディスクの綴りに揃えて比べられるのが、項目がまだ元の
/// 場所に在る間だけだから。外での改名は、大文字と小文字だけの違いを、文書を探すときに直す（`locate`）。
extension EditorSession {
  struct MovePlan {
    /// 動く文書と、その新しいパス。
    fileprivate let moved: [(document: EditorDocument, path: String)]
    /// 列の文書のうち、動く文書の行き先のパスに在って閉じるもの（未保存でない）。
    fileprivate let displaced: [EditorDocument]
  }

  /// `move` で何が動くか（読むだけ）。列の文書のうち動くものの行き先に、別の未保存の文書が在れば nil——1 つのファイルに文書が 2 つでき、
  /// 片方の保存がもう片方を消す。
  func plan(_ move: PathMove) -> MovePlan? {
    var moved: [(document: EditorDocument, path: String)] = []
    var destinations: [String] = []
    var staying: [(document: EditorDocument, path: String)] = []
    let listed = Set(documents.map(ObjectIdentifier.init))
    for document in heldDocuments {
      let path = GitWorktreeRoot.normalizedPath(evenIfMissing: document.url.path)
      let isListed = listed.contains(ObjectIdentifier(document))
      if let destination = move.destination(of: path) {
        moved.append((document, destination))
        if isListed { destinations.append(destination) }
      } else if isListed {
        staying.append((document, path))
      }
    }
    let displaced = staying.filter { other in
      destinations.contains { move.isSamePlace($0, other.path) }
    }.map { $0.document }
    guard !displaced.contains(where: \.isDirty) else { return nil }
    return MovePlan(moved: moved, displaced: displaced)
  }

  /// 動いた文書の場所を替え、行き先に在った文書を列から外す（通知しない）。新しい場所は、文書を開くときと同じく symlink を
  /// 解いた実体のパス。
  func apply(_ plan: MovePlan) {
    remove(plan.displaced)
    for (document, path) in plan.moved {
      relocate(document, to: URL(fileURLWithPath: path).resolvingSymlinksInPath())
    }
  }

  /// 文書を探すときに使う、`url` の実体の URL（symlink を解いた、ディスクの綴り）。外で名前の大文字と小文字だけを変えると、
  /// 開いている文書の場所は前の綴りのまま残るので、同じファイルを前の綴りで指している文書があれば、その場所を直す。文書を探す
  /// 口は必ずここを通る——通らなければ、1 つのファイルに文書が 2 つできる。直した知らせは次のターンに出す（差分が新しい側の
  /// 文書を引く途中にも呼ばれるため）。
  @discardableResult
  func locate(_ url: URL) -> URL {
    let url = url.resolvingSymlinksInPath()
    let path = url.path
    let misspelled = heldDocuments.filter {
      $0.url != url && $0.url.path.caseInsensitiveCompare(path) == .orderedSame
        && $0.url.resolvingSymlinksInPath() == url
    }
    guard !misspelled.isEmpty else { return url }
    for document in misspelled { relocate(document, to: url) }
    DispatchQueue.main.async { [weak self] in self?.onChange?() }
    return url
  }

  /// 動いた文書と閉じた文書を使っている Changes の差分を作り直し、閉じた文書を手放す（通知しない）。差分の対象のパスが今も
  /// 同じ文書を指すなら（大文字と小文字だけの改名）、そのまま使い続ける。
  func settleDiffs(_ plan: MovePlan) {
    for (document, _) in plan.moved {
      remakeDiffs(using: document) { $0.id.url.resolvingSymlinksInPath() != document.url }
    }
    for document in plan.displaced {
      remakeDiffs(using: document)
      release(document)
    }
  }
}
