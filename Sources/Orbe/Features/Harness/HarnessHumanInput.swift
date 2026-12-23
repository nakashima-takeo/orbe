import Foundation

/// 会話へ送る利用者の 1 発話。送れなかったときの戻し先と、やり直す対象は出どころで決まる。
struct HarnessHumanInput: Equatable, Sendable {
  enum Origin: Equatable, Sendable {
    case composer
    case stash(seq: Int)
  }

  let text: String
  let origin: Origin

  static func composer(_ text: String) -> Self {
    Self(text: text, origin: .composer)
  }

  static func stash(_ item: HarnessStashItem) -> Self {
    Self(text: item.text, origin: .stash(seq: item.seq))
  }

  var stashSeq: Int? {
    if case .stash(let seq) = origin { return seq }
    return nil
  }
}
