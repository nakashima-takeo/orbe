import Foundation

@MainActor
final class PrCommentBodies {
  typealias Comment = (id: String, body: String)

  private var byWidth: [CGFloat: [String: PrCommentBody]] = [:]
  private var widths: [CGFloat] = []
  private var typesetting: CGFloat?
  private var wanted: Request?
  var done: () -> Void = {}

  private static let keptWidths = 3

  private struct Request {
    let width: CGFloat
    let comments: [Comment]
    let suggestion: PrCommentBody.Suggestion?
  }

  var isTypesetting: Bool { typesetting != nil }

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
