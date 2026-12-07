import XCTest

@testable import OrbeEditorCore

/// `LinePatch` の代数的不変条件（固定シードのランダム検証）と `limit` 引数の境界——空選択の恒等性・
/// 全選択の到達性・未変更行/範囲外混入の不変性・forward/reverse 補集合双対性・ハンク逐次収束・裸 CR 非生成。
extension LinePatchTests {
  func testRandomPairsSatisfyPatchInvariantsAcrossAllQuadrants() {
    var rng = SeededGenerator(seed: 0x7071)
    for trial in 0..<200 {
      let old = Self.randomContent(&rng)
      let new = Self.randomContent(&rng)
      let label = "trial=\(trial) old=\(String(describing: old)) new=\(String(describing: new))"

      assertIdentityAndFullSelection(old: old, new: new, label: label)
      assertComplementNoiseAndNoBareCR(old: old, new: new, rng: &rng, label: label)
      if case .present(let oldText) = old, case .present(let newText) = new {
        assertHunkByHunkConvergence(old: oldText, new: newText, label: label)
      }
    }
  }

  /// 呼び出し側が渡した `limit` に従って行差分の畳み込み境界が決まる。
  func testCustomLimitBoundsDiffUsedByPatch() {
    let old = "1\n2\n3\n4\n5\n"
    let new = "A\n2\n3\n4\nE\n"
    // 編集距離 4: `.edits(10)` では 2 ハンクに分かれ row 2 は未変更行として除外される。
    let separate = LinePatch.apply(
      old: .present(old), new: .present(new), selection: .init(oldLines: [2]),
      direction: .forward, limit: .edits(10))
    XCTAssertEqual(separate, .init(content: .present(old), changed: false))

    // `.edits(2)` では 1 ハンク（0..<5）に畳まれるため row 2 の選択が効く。
    let collapsed = LinePatch.apply(
      old: .present(old), new: .present(new), selection: .init(oldLines: [2]),
      direction: .forward, limit: .edits(2))
    XCTAssertEqual(collapsed, .init(content: .present("1\n2\n4\n5\n"), changed: true))
  }

  // MARK: - 不変条件アサーション

  private func assertIdentityAndFullSelection(
    old: LinePatch.Content, new: LinePatch.Content, label: String
  ) {
    let fwdEmpty = LinePatch.apply(old: old, new: new, selection: .init(), direction: .forward)
    XCTAssertTrue(Self.bytesEqual(fwdEmpty.content, old), "forward 空選択 \(label)")
    XCTAssertFalse(fwdEmpty.changed, "forward 空選択 changed \(label)")

    let revEmpty = LinePatch.apply(old: old, new: new, selection: .init(), direction: .reverse)
    XCTAssertTrue(Self.bytesEqual(revEmpty.content, new), "reverse 空選択 \(label)")
    XCTAssertFalse(revEmpty.changed, "reverse 空選択 changed \(label)")

    let (allOld, allNew) = Self.changedLines(old: old, new: new)
    let all = LinePatch.Selection(oldLines: allOld, newLines: allNew)
    let expectsChange = !Self.bytesEqual(old, new)

    let fwdAll = LinePatch.apply(old: old, new: new, selection: all, direction: .forward)
    XCTAssertTrue(Self.bytesEqual(fwdAll.content, new), "forward 全選択 \(label)")
    XCTAssertEqual(fwdAll.changed, expectsChange, "forward 全選択 changed \(label)")

    let revAll = LinePatch.apply(old: old, new: new, selection: all, direction: .reverse)
    XCTAssertTrue(Self.bytesEqual(revAll.content, old), "reverse 全選択 \(label)")
    XCTAssertEqual(revAll.changed, expectsChange, "reverse 全選択 changed \(label)")
  }

  private func assertComplementNoiseAndNoBareCR(
    old: LinePatch.Content, new: LinePatch.Content, rng: inout SeededGenerator, label: String
  ) {
    let (allOld, allNew) = Self.changedLines(old: old, new: new)
    var subOld = Set<Int>()
    var subNew = Set<Int>()
    for idx in allOld where rng.next() & 1 == 0 { subOld.insert(idx) }
    for idx in allNew where rng.next() & 1 == 0 { subNew.insert(idx) }

    let sub = LinePatch.Selection(oldLines: subOld, newLines: subNew)
    let comp = LinePatch.Selection(
      oldLines: allOld.subtracting(subOld), newLines: allNew.subtracting(subNew))
    let fwd = LinePatch.apply(old: old, new: new, selection: sub, direction: .forward)
    let rev = LinePatch.apply(old: old, new: new, selection: comp, direction: .reverse)
    XCTAssertTrue(Self.bytesEqual(fwd.content, rev.content), "補集合双対性 \(label)")
    XCTAssertFalse(Self.containsBareCR(fwd.content), "裸 CR 非生成 \(label)")

    // 未変更行と範囲外の行番号を混ぜても結果は 1 バイトも変わらない。
    let noisyOld = subOld.union(Self.unchangedAndOutOfRange(changed: allOld, count: 16))
    let noisyNew = subNew.union(Self.unchangedAndOutOfRange(changed: allNew, count: 16))
    let noisy = LinePatch.apply(
      old: old, new: new, selection: .init(oldLines: noisyOld, newLines: noisyNew),
      direction: .forward)
    XCTAssertTrue(Self.bytesEqual(noisy.content, fwd.content), "未変更行/範囲外の不変性 \(label)")
    XCTAssertEqual(noisy.changed, fwd.changed, "未変更行/範囲外の changed \(label)")
  }

  private func assertHunkByHunkConvergence(old: String, new: String, label: String) {
    let initial = LineDiff.hunks(old: old, new: new, limit: .edits(10_000))
    guard !initial.isEmpty else { return }

    var curFwd = old
    var remaining = initial
    for _ in 0..<initial.count {
      let step = LinePatch.apply(
        old: .present(curFwd), new: .present(new), selection: .hunk(remaining[0]),
        direction: .forward)
      XCTAssertTrue(step.changed, "forward 逐次収束 changed \(label)")
      guard case .present(let next) = step.content else { return XCTFail("present 期待 \(label)") }
      XCTAssertFalse(Self.containsBareCR(.present(next)), "forward 逐次収束 裸 CR \(label)")
      let nextHunks = LineDiff.hunks(old: next, new: new, limit: .edits(10_000))
      XCTAssertLessThan(nextHunks.count, remaining.count, "forward ハンク数減少 \(label)")
      curFwd = next
      remaining = nextHunks
      if remaining.isEmpty { break }
    }
    XCTAssertTrue(curFwd.utf8.elementsEqual(new.utf8), "forward 逐次収束到達 \(label)")

    var curRev = new
    remaining = initial
    for _ in 0..<initial.count {
      let step = LinePatch.apply(
        old: .present(old), new: .present(curRev), selection: .hunk(remaining[remaining.count - 1]),
        direction: .reverse)
      XCTAssertTrue(step.changed, "reverse 逐次収束 changed \(label)")
      guard case .present(let next) = step.content else { return XCTFail("present 期待 \(label)") }
      XCTAssertFalse(Self.containsBareCR(.present(next)), "reverse 逐次収束 裸 CR \(label)")
      let nextHunks = LineDiff.hunks(old: old, new: next, limit: .edits(10_000))
      XCTAssertLessThan(nextHunks.count, remaining.count, "reverse ハンク数減少 \(label)")
      curRev = next
      remaining = nextHunks
      if remaining.isEmpty { break }
    }
    XCTAssertTrue(curRev.utf8.elementsEqual(old.utf8), "reverse 逐次収束到達 \(label)")
  }

  // MARK: - テストデータ生成・補助

  private static let alphabet = ["a", "b", "c", "d", "", "caf\u{E9}", "cafe\u{301}"]

  private static func randomContent(_ rng: inout SeededGenerator) -> LinePatch.Content {
    switch rng.next() % 12 {
    case 0: return .absent
    case 1: return .present("")
    default: break
    }
    let lineCount = Int(rng.next() % 8) + 1
    let useCRLF = (rng.next() % 2) == 0
    let trailingNL = (rng.next() % 2) == 0
    let eol = useCRLF ? "\r\n" : "\n"
    var lines: [String] = []
    for _ in 0..<lineCount {
      lines.append(alphabet[Int(rng.next() % UInt64(alphabet.count))])
    }
    let text = lines.joined(separator: eol) + (trailingNL ? eol : "")
    return .present(text)
  }

  private static func changedLines(
    old: LinePatch.Content, new: LinePatch.Content
  ) -> (old: Set<Int>, new: Set<Int>) {
    switch (old, new) {
    case (.absent, .absent):
      return ([], [])
    case (.absent, .present(let text)):
      return ([], Set(0..<max(1, physicalLineCount(text))))
    case (.present(let text), .absent):
      return (Set(0..<max(1, physicalLineCount(text))), [])
    case (.present(let oldText), .present(let newText)):
      let hunks = LineDiff.hunks(old: oldText, new: newText, limit: .edits(10_000))
      return (Set(hunks.flatMap(\.oldLines)), Set(hunks.flatMap(\.newLines)))
    }
  }

  private static func physicalLineCount(_ text: String) -> Int {
    guard !text.isEmpty else { return 0 }
    let lfs = text.utf8.filter { $0 == 0x0A }.count
    return text.utf8.last == 0x0A ? lfs : lfs + 1
  }

  private static func unchangedAndOutOfRange(changed: Set<Int>, count: Int) -> Set<Int> {
    var noise: Set<Int> = [-1, 999]
    for i in 0..<count where !changed.contains(i) { noise.insert(i) }
    return noise
  }

  private static func bytesEqual(_ lhs: LinePatch.Content, _ rhs: LinePatch.Content) -> Bool {
    switch (lhs, rhs) {
    case (.absent, .absent): true
    case (.present(let a), .present(let b)): a.utf8.elementsEqual(b.utf8)
    default: false
    }
  }

  private static func containsBareCR(_ content: LinePatch.Content) -> Bool {
    guard case .present(let text) = content else { return false }
    let bytes = Array(text.utf8)
    for i in bytes.indices where bytes[i] == 0x0D {
      if i + 1 >= bytes.count || bytes[i + 1] != 0x0A { return true }
    }
    return false
  }
}
