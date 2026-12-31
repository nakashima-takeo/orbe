extension Permission {
  var question: String {
    switch (materials.contains(where: \.isDiff), materials.contains(where: \.isCommand)) {
    case (true, true): "ファイル編集とコマンド実行を許可しますか"
    case (true, false): "ファイルの編集を許可しますか"
    case (false, true): "コマンドの実行を許可しますか"
    case (false, false): "操作の実行を許可しますか"
    }
  }

  var isDescribedOnlyByTitle: Bool { materials.allSatisfy(\.isArguments) }

  var isIncomplete: Bool { omittedMaterials > 0 || materials.contains(where: \.isTruncated) }
}

extension Material {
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
