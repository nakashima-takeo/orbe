import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレット「ハーネスのフォールバック」の優先順の編集で、書き込みに失敗したとき・編集中に設定 DB が壊れたときの
/// 表示と選択、候補の置換とピッカーの `Esc` の戻り先を守る。
extension SettingsPaletteHarnessFallbackTests {
  private struct CorruptibleStore {
    let store: HarnessConfigStore
    let raw: SQLiteDatabase
    let dbFile: URL
  }

  private var pickerPlaceholder: String {
    L10n.string(.settingsHarnessFallbackPickerPlaceholder, .ja)
  }

  /// 書き込みが失敗しても優先順と選択を保って失敗理由を示し、ピッカーでは入力内容を保ち、入力を変更すると理由を消す。
  /// 失敗が解消すれば同じ操作で保存できる。
  func testWriteFailureShowsReasonWhileKeepingSelectionAndPickerInput() throws {
    let fx = try openCorruptibleStore("fallback-write-failure")
    defer { fx.store.close() }
    try fx.store.setGlobalFallbackPriority([opus], scope: .global)
    try fx.raw.exec(
      """
      CREATE TRIGGER block_insert BEFORE INSERT ON global_fallback_priority
      BEGIN SELECT RAISE(ABORT, 'blocked'); END;
      CREATE TRIGGER block_update BEFORE UPDATE ON global_fallback_priority
      BEGIN SELECT RAISE(ABORT, 'blocked'); END;
      CREATE TRIGGER block_delete BEFORE DELETE ON global_fallback_priority
      BEGIN SELECT RAISE(ABORT, 'blocked'); END;
      """)
    let palette = open(context: makeContext(store: fx.store))
    let global = { fx.store.snapshot().fallback.globalChain }

    palette.render.selected = try row("claude-opus-4-6 (claude)", in: palette)
    palette.render.onDelete()
    XCTAssertEqual(global(), [opus])
    XCTAssertTrue(palette.render.rows.contains { $0.failure }, "失敗理由の行を出す")
    XCTAssertEqual(
      palette.render.rows[palette.render.selected].label, "claude-opus-4-6 (claude)", "操作した行を選んだまま")

    try addCandidate("codex gpt-5.4", in: palette)
    XCTAssertEqual(palette.render.placeholder, pickerPlaceholder, "失敗してもピッカーを閉じない")
    XCTAssertEqual(palette.render.rows.first?.failure, true)
    XCTAssertEqual(palette.render.query, "codex gpt-5.4")
    palette.render.query = "codex gpt-5.5"
    palette.render.onQueryChange()
    XCTAssertNotEqual(palette.render.rows.first?.failure, true, "入力の変更で失敗理由を消す")

    try fx.raw.exec(
      "DROP TRIGGER block_insert; DROP TRIGGER block_update; DROP TRIGGER block_delete;")
    palette.render.onActivate()
    XCTAssertEqual(global(), [opus, HarnessFallbackCandidate(kind: .codex, model: "gpt-5.5")])
    XCTAssertFalse(palette.render.rows.contains { $0.failure })
  }

  /// 編集中に設定 DB が壊れたら、ピッカーを閉じて優先順の節を失敗理由の行に置き換え、編集できなくする。
  func testDatabaseCorruptionWhileEditingClosesPickerAndPrioritySection() throws {
    let fx = try openCorruptibleStore("fallback-corruption")
    defer { fx.store.close() }
    try fx.store.setGlobalFallbackPriority([opus], scope: .global)
    let palette = open(context: makeContext(store: fx.store))
    palette.render.selected = try row("候補を追加", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.render.placeholder, pickerPlaceholder, "前提: ピッカーを開いている")

    try corrupt(fx)
    palette.render.query = "codex gpt-5.4"
    palette.render.onQueryChange()
    palette.render.onActivate()

    XCTAssertFalse(fx.store.isAvailable, "前提: 書き込みで破損を検知した")
    XCTAssertNotEqual(palette.render.placeholder, pickerPlaceholder)
    XCTAssertTrue(palette.render.rows.contains { $0.failure })
    XCTAssertFalse(hasRow("候補を追加", in: palette))
    XCTAssertFalse(hasRow("claude-opus-4-6 (claude)", in: palette))
  }

  /// 候補行の `Enter` は置換のピッカーを開き、`Esc` と確定はどちらも同じ位置の行へ戻る。
  func testReplacePickerReturnsToSameCandidateRowOnEscAndCommit() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setGlobalFallbackPriority([opus, gpt], scope: .global)
    let palette = open(context: makeContext(store: store))
    let selectedLabel = { palette.render.rows[palette.render.selected].label }

    palette.render.selected = try row("claude-opus-4-6 (claude)", in: palette)
    palette.render.onActivate()
    XCTAssertEqual(palette.render.placeholder, pickerPlaceholder)
    palette.render.onEscape()
    XCTAssertEqual(store.snapshot().fallback.globalChain, [opus, gpt])
    XCTAssertEqual(selectedLabel(), "claude-opus-4-6 (claude)")

    palette.render.onActivate()
    palette.render.query = "claude claude-sonnet-4-5"
    palette.render.onQueryChange()
    palette.render.onActivate()
    let sonnet = HarnessFallbackCandidate(kind: .claude, model: "claude-sonnet-4-5")
    XCTAssertEqual(store.snapshot().fallback.globalChain, [sonnet, gpt], "同じ位置を置き換える")
    XCTAssertEqual(selectedLabel(), "claude-sonnet-4-5 (claude)")
  }

  private func openCorruptibleStore(_ subdir: String) throws -> CorruptibleStore {
    let folder = TestScratch.caseDir.appendingPathComponent("\(subdir)/config", isDirectory: true)
    HarnessConfigStore.open(folder: folder).close()
    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
    return CorruptibleStore(store: store, raw: raw, dbFile: dbFile)
  }

  private func corrupt(_ fx: CorruptibleStore) throws {
    let size =
      (try FileManager.default.attributesOfItem(atPath: fx.dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: fx.dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try fx.raw.exec("PRAGMA shrink_memory;")
  }
}
