import XCTest

@testable import Orbe

extension Array where Element == HarnessStreamItem {
  var flattenedLogs: [HarnessStreamLogItem] {
    flatMap { item -> [HarnessStreamLogItem] in
      switch item.kind {
      case .log(let log): [log]
      case .workGroup(let group): group.steps.map(\.log)
      case .userTurn, .assistantMessage, .turnMeta, .parentHandoff: []
      }
    }
  }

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
