import Foundation

/// 本文の幅ごとに組んだコメントの本文を覚え、無ければ裏で組む（→ code.md の「載せる側の作り方」）。絵を問われた幅の覚えが
/// 無い間は、ほかの幅で組んだ同じ本文（仮の層）で絵を組ませ、組み終えたら `done` で描き直させる。覚える幅は最近使った数個だけ。
@MainActor
final class PrCommentBodies {
  /// コメントの id と本文。
  typealias Comment = (id: String, body: String)

  private var byWidth: [CGFloat: [String: PrCommentBody]] = [:]
  /// 覚えた幅（使った時が古い順）。
  private var widths: [CGFloat] = []
  /// 裏で組んでいる幅と、組み終えた後に組みたい幅。
  private var typesetting: CGFloat?
  private var wanted: Request?
  /// 組み終えた（覚えから絵を組めるようになった）。
  var done: () -> Void = {}

  private static let keptWidths = 3

  /// 組む頼み——本文の幅・コメント・提案の段の材料。
  private struct Request {
    let width: CGFloat
    let comments: [Comment]
    let suggestion: PrCommentBody.Suggestion?
  }

  /// 裏で組んでいる。
  var isTypesetting: Bool { typesetting != nil }

  /// 本文の幅 `width` と提案の段の材料 `suggestion`（無ければ、提案の段をコードブロックとして組む）で組んだコメント
  /// `comments` の本文。覚えに無いコメントは裏で組み始め、その間はほかの幅で組んだ同じ本文を返す（どの幅でも組んでいなければ
  /// 返さない）。返した本文の幅が `width` と違うことがある。
  func bodies(
    _ comments: [Comment], suggestion: PrCommentBody.Suggestion?, width: CGFloat
  ) -> [String: PrCommentBody] {
    if widths.last != width, let used = widths.firstIndex(of: width) {
      widths.append(widths.remove(at: used))
    }
    let known = byWidth[width] ?? [:]
    let missing = comments.filter { known[$0.id]?.matches($0.body, suggestion) != true }
    guard !missing.isEmpty else { return known }
    request(missing, suggestion: suggestion, width: width)
    var result = known
    for comment in missing {
      result[comment.id] = widths.reversed().lazy.compactMap { [byWidth] in
        byWidth[$0]?[comment.id]
      }.first { $0.matches(comment.body, suggestion) }
    }
    return result
  }

  private func request(
    _ comments: [Comment], suggestion: PrCommentBody.Suggestion?, width: CGFloat
  ) {
    guard typesetting == nil else {
      wanted = Request(width: width, comments: comments, suggestion: suggestion)
      return
    }
    typesetting = width
    Task.detached(priority: .userInitiated) { [weak self] in
      let bodies = comments.map {
        ($0.id, PrCommentBody.make($0.body, comment: $0.id, suggestion: suggestion, width: width))
      }
      await MainActor.run { [weak self] in self?.store(bodies, width: width) }
    }
  }

  private func store(_ bodies: [(String, PrCommentBody)], width: CGFloat) {
    typesetting = nil
    if byWidth[width] == nil {
      widths.append(width)
      if widths.count > Self.keptWidths { byWidth[widths.removeFirst()] = nil }
    }
    for (id, body) in bodies { byWidth[width, default: [:]][id] = body }
    let next = wanted
    wanted = nil
    if let next {
      let known = byWidth[next.width] ?? [:]
      let missing = next.comments.filter {
        known[$0.id]?.matches($0.body, next.suggestion) != true
      }
      if !missing.isEmpty { request(missing, suggestion: next.suggestion, width: next.width) }
    }
    done()
  }
}
