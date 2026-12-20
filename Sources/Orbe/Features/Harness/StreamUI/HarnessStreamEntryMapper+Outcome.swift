import Foundation

/// ターン結果（`outcome`）の表示片と、完了ターンの着地メタ（種別・モデル・所要時間）の整形。
extension HarnessStreamEntryMapper {
  /// ターン結果の写像。報告先送りはログ行、待ち条件なしの着地完了はメタ行（メタなしは区間境界）、
  /// 全候補枯渇による停止は枯渇ログ、子・質問・親待ちへの途中完了は作業区間を分断しない透過扱いにする。
  static func mapOutcomeEntry(id: String, outcome: HarnessTurnOutcome) -> CommittedMapping {
    switch outcome {
    case .completed(let waits, _, let held, let meta):
      if held {
        return .pieces([
          .log(
            makeLog(
              id: id, dot: .idle, verb: .key(.harnessLogVerbReport),
              main: .key(.harnessLogReportDeferredMain),
              note: .key(.harnessLogNoteReportDeferred)))
        ])
      }
      if !waits.isEmpty { return .transparent }
      guard let meta, let display = turnMetaDisplay(meta) else { return .boundary }
      return .pieces([MappedPiece(id: id, isTurnAnchor: false, kind: .turnMeta(display))])
    case .cancelled(let cause):
      return .pieces([
        .log(
          makeLog(
            id: id, dot: .warning, verb: .key(.harnessLogVerbCancelled),
            main: .key(cancelCauseKey(cause))))
      ])
    case .failed(_, _, .some(let detail)):
      return .pieces([
        .log(mapFallbackExhausted(id: id, mode: .stopped, detail: detail, isWaiting: false))
      ])
    case .failed(let reason, let waits, nil):
      var body = BodyBuilder()
      body.appendCode(reason)
      for wait in waits { body.appendDetailLine(waitDetail(wait)) }
      let note: HarnessDisplayText? =
        waits.isEmpty
        ? nil
        : .plural(
          count: waits.count,
          one: .harnessLogNoteWaitsCountOne,
          other: .harnessLogNoteWaitsCountOther)
      return .pieces([
        .log(
          makeLog(
            id: id, dot: .failure, verb: .key(.harnessLogVerbFailed),
            main: .raw(HarnessTextSanitizer.sanitizeTitle(reason, limit: 100)),
            note: note, bodyBlocks: body.build()))
      ])
    }
  }

  /// 完了メタの 1 行の部品（`<model> (<cli>) · <所要時間>`）。表示できる項目が無ければ `nil`。
  static func turnMetaDisplay(_ meta: HarnessTurnMeta) -> HarnessTurnMetaDisplay? {
    let model = HarnessTextSanitizer.sanitizeOptionalTitle(meta.model).flatMap {
      $0.isEmpty ? nil : $0
    }
    let display = HarnessTurnMetaDisplay(
      modelPair: meta.kind.map { .modelPair(kind: $0, model: model) },
      modelOnly: meta.kind == nil ? model : nil,
      duration: meta.durationMs.map(formatTurnDuration(ms:)))
    return display.modelPair == nil && display.modelOnly == nil && display.duration == nil
      ? nil : display
  }

  /// ロケール非依存の所要時間表記。1 分未満は 0.1 秒単位、1 時間未満は分秒、それ以上は時分。
  /// 0.1 秒丸めで 60 秒へ繰り上がる値（59.95 秒以上）は分秒表記へ送り、`60.0s` を出さない。
  static func formatTurnDuration(ms: Int) -> String {
    let clamped = max(0, ms)
    let tenths = (clamped + 50) / 100
    if tenths < 600 {
      return "\(tenths / 10).\(tenths % 10)s"
    }
    let totalSec = (clamped + 500) / 1000
    if totalSec < 3_600 {
      return "\(totalSec / 60)m \(totalSec % 60)s"
    }
    return "\(totalSec / 3_600)h \((totalSec % 3_600) / 60)m"
  }
}
