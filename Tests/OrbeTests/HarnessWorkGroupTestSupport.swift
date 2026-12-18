import XCTest

@testable import Orbe

extension Array where Element == HarnessStreamItem {
  /// 単体の 1 行ログと作業グループ内ステップのログを、表示順に平坦化する。
  var flattenedLogs: [HarnessStreamLogItem] {
    flatMap { item -> [HarnessStreamLogItem] in
      switch item.kind {
      case .log(let log): [log]
      case .workGroup(let group): group.steps.map(\.log)
      case .userTurn, .assistantMessage, .turnMeta, .parentHandoff: []
      }
    }
  }

  /// 単体の 1 行ログだけ（作業グループへ畳まれない構造イベント）。
  var standaloneLogs: [HarnessStreamLogItem] {
    compactMap { item in
      if case .log(let log) = item.kind { return log }
      return nil
    }
  }

  var workGroups: [HarnessWorkGroup] {
    compactMap { item in
      if case .workGroup(let group) = item.kind { return group }
      return nil
    }
  }
}

extension HarnessStreamEntryMapper.PendingProjection {
  /// 進行中投影だけを（確定なしで）表示列へ合成した結果。
  var composedItems: [HarnessStreamItem] {
    HarnessStreamEntryMapper.composeDisplayedItems(committed: .empty, pending: self).items
  }
}

func unwrapWorkGroup(
  _ item: HarnessStreamItem?, file: StaticString = #filePath, line: UInt = #line
) throws -> HarnessWorkGroup {
  guard case .workGroup(let group)? = item?.kind else {
    XCTFail("作業グループではない: \(String(describing: item?.kind))", file: file, line: line)
    throw CancellationError()
  }
  return group
}
