import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧の差分の並びのスクロールの 1 歩（見えている範囲が区画 1 つぶん進み、近くの区画を用意し直す）で、面の並びへ置き直す
/// 区画は、近くの区画とそこから外れた区画だけで、並びのファイルの数に依らない——50 ファイルでも 5,000 ファイルでも同じ区画を
/// 置き直し、列を丸ごと置かない。区画の中身は、両側を丸ごと置き換える差分（その場で中身が決まる）。
///
/// 壊れると何が起きるか: 変更ファイルが数千ある一覧で、スクロールの 1 歩ごとに全部の区画を置き直し、スクロールが固まる。
@MainActor
final class EditorDiffListStepTests: OrbeTestCase {
  func testAStepPlacesTheSameSectionsForFiftyAndFiveThousandFiles() throws {
    let small = try stepWork(files: 50)
    let large = try stepWork(files: 5_000)
    XCTAssertTrue(small.placed.contains("f21.swift"), "前提: 1 歩で近づいた区画を置き直す")
    XCTAssertEqual(large.placed, small.placed, "置き直す区画はファイルの数に依らない")
    XCTAssertEqual(small.wholeLists, 0, "1 歩で列を丸ごと置かない")
    XCTAssertEqual(large.wholeLists, 0, "1 歩で列を丸ごと置かない")
  }

  // MARK: - 足場

  /// `count` ファイルの一覧を高さ 600 の並びで見せ、区画 20 の頭へ送って近くを用意し終えてから、区画 21 の頭へ送って近くを
  /// 用意し終えるまでに、面の並びへ置き直した区画（ファイルのパス）と、列を丸ごと置いた回数を返す。
  private func stepWork(files count: Int) throws -> (placed: Set<String>, wholeLists: Int) {
    let base = EditorSurfaces(queriesRoot: nil)
    var recorder: StackRecorder?
    let surfaces = EditorSurfaces(
      registry: base.registry, make: base.make,
      makeStack: {
        let stack = (base.makeStack($0) as? MetalSurfaceStack).map(StackRecorder.init)
        recorder = stack
        return stack
      }, language: base.language, batch: { transactMetalTextSurfaces($0, then: $1) })
    let keys = (0..<count).map {
      EditorDiff.Key(root: "/work", path: "f\($0).swift", kind: .staged)
    }
    let list = try EditorDiffList(
      shape: .files, files: keys, surfaces: surfaces,
      documentStack: { _ in preconditionFailure("ステージ済みの差分は文書の面を借りない") },
      makeDiff: { EditorDiff(id: $0, source: ReplacedSides(), surfaces: surfaces) })
    defer { list.close() }
    let stack = try XCTUnwrap(recorder)
    stack.inner.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 400, right: 400))
    move(list, stack.inner, to: keys[20])
    stack.reset()
    move(list, stack.inner, to: keys[21])
    return (
      Set(stack.placed.compactMap { ($0.base as? EditorDiff.Key)?.path }), stack.wholeLists
    )
  }

  /// 並びの頭を区画 `key` の頭へ送り、近くの区画を用意し終えるまで main の run loop を回す。
  private func move(_ list: EditorDiffList, _ stack: MetalSurfaceStack, to key: EditorDiff.Key) {
    stack.scroll(toSection: AnyHashable(key))
    stack.place.flush()
    pumpMain(
      until: {
        !list.preparingScheduled && list.stack.visibleSections.first == AnyHashable(key)
          && list.prepared.values.allSatisfy { $0.content == .ready }
      }, "近くの区画を用意する")
  }
}

/// 両側を丸ごと置き換える出どころ（その場で中身が決まる。git を読まない）。
@MainActor
private final class ReplacedSides: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?

  func resolve() -> EditorDiff.Resolution {
    .revisionsReplacing(EditorDiff.SideTexts(old: "let a = 1\n", new: "let a = 2\nlet b = 3\n"))
  }

  var isCaughtUp: Bool { true }
}

/// 面の並びへの頼みを中の並びへ渡し、置き直した区画の id と、列を丸ごと置いた回数を覚える。
@MainActor
private final class StackRecorder: SurfaceStack {
  let inner: MetalSurfaceStack
  private(set) var placed: [AnyHashable] = []
  private(set) var wholeLists = 0

  init(_ inner: MetalSurfaceStack) {
    self.inner = inner
  }

  func reset() {
    placed = []
    wholeLists = 0
  }

  var view: NSView { inner.view }
  var responder: NSView { inner.responder }

  var delegate: SurfaceStackDelegate? {
    get { inner.delegate }
    set { inner.delegate = newValue }
  }

  var host: (any TextSurfaceHost)? {
    get { inner.host }
    set { inner.host = newValue }
  }

  func setSections(_ sections: [StackSection], layout: StackLayout) {
    wholeLists += 1
    inner.setSections(sections, layout: layout)
  }

  func updateSections(_ sections: [StackSection], layout: StackLayout) {
    placed.append(contentsOf: sections.map(\.id))
    inner.updateSections(sections, layout: layout)
  }

  var keySurface: (any TextSurface)? {
    get { inner.keySurface }
    set { inner.keySurface = newValue }
  }

  var isBodyPrimary: Bool { inner.isBodyPrimary }
  func focusBody(of surface: (any TextSurface)?) { inner.focusBody(of: surface) }

  var visibleSections: [AnyHashable] { inner.visibleSections }
  var nearbySections: [AnyHashable] { inner.nearbySections }
  var anchorSection: AnyHashable? { inner.anchorSection }
  func userDidInput() { inner.userDidInput() }
  func scroll(toSection id: AnyHashable, motion: ScrollMotion) {
    inner.scroll(toSection: id, motion: motion)
  }
  var isGliding: Bool { inner.isGliding }
  var horizontalPosition: CGFloat { inner.horizontalPosition }
  var verticalPosition: CGFloat { inner.verticalPosition }
  func scroll(toX x: CGFloat) { inner.scroll(toX: x) }
  func adjustScroll(by deltaY: CGFloat) { inner.adjustScroll(by: deltaY) }
  func viewY(of row: NumberSelectRow, group: Int, in surface: any TextSurface) -> CGFloat? {
    inner.viewY(of: row, group: group, in: surface)
  }
  func redrawZone(_ zone: SurfaceZone) { inner.redrawZone(zone) }
  func buttonFrame(of id: AnyHashable, in zone: SurfaceZone) -> CGRect? {
    inner.buttonFrame(of: id, in: zone)
  }
  func close() { inner.close() }
}
