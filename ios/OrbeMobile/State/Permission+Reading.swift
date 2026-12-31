extension Permission {
  var question: String {
    switch (materials.contains(where: \.isDiff), materials.contains(where: \.isCommand)) {
    case (true, true): "ファイル編集とコマンド実行を許可しますか"
    case (true, false): "ファイルの編集を許可しますか"
    case (false, true): "コマンドの実行を許可しますか"
    case (false, false): "操作の実行を許可しますか"
    }
  }

  var visibleTitle: String? {
    let words = title.singleLine
    guard !words.isEmpty, !materials.contains(where: { $0.repeats(words) }) else { return nil }
    return title
  }

  var isDescribedOnlyByTitle: Bool { materials.allSatisfy(\.isArguments) }

  var isIncomplete: Bool { omittedMaterials > 0 || materials.contains(where: \.isTruncated) }
}

extension Material {
  fileprivate func repeats(_ title: String) -> Bool {
    switch self {
    case .command(let excerpt), .text(let excerpt): excerpt.text.singleLine.hasPrefix(title)
    case .diff(let diff): diff.path.singleLine == title
    case .arguments: false
    }
  }

  fileprivate var isDiff: Bool {
    if case .diff = self { true } else { false }
  }

  fileprivate var isCommand: Bool {
    if case .command = self { true } else { false }
  }

  fileprivate var isArguments: Bool {
    if case .arguments = self { true } else { false }
  }

  fileprivate var isTruncated: Bool {
    switch self {
    case .command(let excerpt), .text(let excerpt), .arguments(let excerpt): excerpt.isTruncated
    case .diff(let diff): diff.isTruncated
    }
  }
}

extension String {
  var markingBlankLines: String {
    replacing(/\R(?:\h*\R){3,}/) { match in
      "\n⋯ 空行 \(match.output.count(where: \.isNewline) - 1) 行\n"
    }
  }

  fileprivate var singleLine: String {
    let words = split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.hasSuffix("…") ? String(words.dropLast()) : words
  }
}
