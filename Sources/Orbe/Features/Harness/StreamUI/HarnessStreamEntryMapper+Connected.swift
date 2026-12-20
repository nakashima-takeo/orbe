import Foundation

/// 接続ログ（初回・再開・ハンドオフ後の接続）と、接続時に送らなかった外部 MCP サーバーの理由行。
extension HarnessStreamEntryMapper {
  static func mapConnected(id: String, info: HarnessConnectedEntry) -> HarnessStreamLogItem {
    let safeAgent = HarnessTextSanitizer.sanitizeTitle(info.agent)
    let safeVersion = HarnessTextSanitizer.sanitizeOptionalTitle(info.version)
    let safeModel = HarnessTextSanitizer.sanitizeOptionalTitle(info.model)
    let versionSuffix = safeVersion.map { " \($0)" } ?? ""
    let modelSuffix = safeModel.map { " / \($0)" } ?? ""
    var body = BodyBuilder()
    if let role = HarnessTextSanitizer.sanitizeOptionalTitle(info.role) {
      body.appendDetailLine(.raw(role))
    }
    if let source = info.roleSource { body.appendDetailLine(roleLayerDetail(source)) }
    let delivery = info.systemPromptDelivery == .standard ? "standard" : "antigravityMeta"
    body.appendDetailLine(.formatString(.harnessLogDetailSystemPrompt, delivery))
    if !info.tools.isEmpty {
      body.appendJoinedTitles(info.tools, key: .harnessLogDetailTools)
    }
    for excluded in info.excludedMCPServers {
      body.appendDetailLine(mcpExclusionDetail(excluded))
    }
    let note = HarnessDisplayText.key(
      info.resumed ? .harnessLogNoteReconnected : .harnessLogNoteConnected)
    let hasExclusions = !info.excludedMCPServers.isEmpty
    return makeLog(
      id: id, dot: hasExclusions ? .warning : .chevron, verb: .key(.harnessLogVerbConnected),
      main: .raw("\(safeAgent)\(versionSuffix)\(modelSuffix)"),
      note: hasExclusions
        ? .joined(
          separator: " · ",
          [
            note,
            .plural(
              count: info.excludedMCPServers.count, one: .harnessLogNoteMCPExcludedOne,
              other: .harnessLogNoteMCPExcludedOther),
          ])
        : note,
      bodyBlocks: body.build())
  }

  /// 外部 MCP サーバーの除外理由行。サーバー名は無害化して出す。
  static func mcpExclusionDetail(_ excluded: HarnessExcludedMCPServer) -> HarnessDisplayText {
    .formatString(
      mcpExclusionKey(excluded.reason), HarnessTextSanitizer.sanitizeTitle(excluded.name))
  }

  static func mcpExclusionKey(_ reason: HarnessExcludedMCPServer.Reason) -> L10nKey {
    switch reason {
    case .commandNotFound: .harnessLogMCPExcludedCommandNotFound
    case .httpUnsupported: .harnessLogMCPExcludedHTTPUnsupported
    }
  }
}
