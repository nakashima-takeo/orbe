import AppKit
import OrbeEditorCore

/// 面の取引をまとめて確定する 1 か所。確定の単位は、整合の単位——スクロールを共にする 2 面と、載せる側が 1 つの操作に
/// まとめた面——で、面 1 枚ではない。
///
/// - スクロールを共にする 2 面は、取引を共にする: 片方の面の取引が進んでいる間に、もう片方の面で開いた取引は、その取引の
///   終わりまで確定を待ち、2 面は一緒に確定する。
/// - 載せる側は、いくつかの面への操作（view の枠の変更を含む）を `perform` で 1 つにまとめられる: 中で触れた面は、どれも
///   一番外側の `perform` の終わりに確定する。
///
/// 確定は、決まった順で行う——絵の差し込みを今に合わせる（載せる側を呼ぶ。その中で開いた取引は、同じ確定に入る）→ 各面の
/// 折り返しを写しと幅に揃える → 各面の位置と範囲と材料の書き込みを決める → 最後に、各面が載せる側と入力の仕組みへ知らせる。
/// 折り返しを揃えてから知らせるまでの間は、面の外を呼ばない。知らせへの反応で開く取引は、次の確定になる。
@MainActor
enum SurfaceTransactions {
  /// `perform` の入れ子の深さ（確定が絵の差し込みを合わせている間も 1 つ深い）。
  private static var depth = 0
  /// 一番外側の `transact` が進んでいる面の数。
  private static var running = 0
  /// 一番外側の `transact` が終わり、確定を待っている面。
  private static var held: [MetalTextSurface] = []
  /// 確定の後に行う仕事（積んだ順）と、進んでいる確定の数。
  private static var followUps: [() -> Void] = []
  private static var committing = 0

  /// `body` の中で触れた面を、`body` の終わりにまとめて確定する（入れ子なら、一番外側の終わり）。`then` は、その確定の後に
  /// 行う仕事。
  static func perform(_ body: () -> Void, then: (() -> Void)?) {
    depth += 1
    body()
    depth -= 1
    if let then { followUps.append(then) }
    settle()
  }

  /// 面が取引を開いた。
  static func began() { running += 1 }

  /// 面 `surface` の一番外側の `transact` が終わった。
  static func finished(_ surface: MetalTextSurface) {
    running -= 1
    surface.transaction?.held = true
    held.append(surface)
    settle()
  }

  /// 確定できる面を確定し、進んでいる取引も確定も無くなったら、確定の後の仕事を行う。
  private static func settle() {
    guard depth == 0 else { return }
    let ready = takeReady()
    if !ready.isEmpty { commit(ready) }
    guard running == 0, held.isEmpty, committing == 0 else { return }
    while !followUps.isEmpty { followUps.removeFirst()() }
  }

  /// 確定を待っている面のうち、スクロールを共にする相手の取引が進んでいないもの。
  private static func takeReady() -> [MetalTextSurface] {
    let ready = held.filter { surface in
      surface.scrollGroup.allSatisfy { $0.transaction?.held ?? true }
    }
    guard !ready.isEmpty else { return [] }
    held.removeAll { surface in ready.contains { $0 === surface } }
    return ready
  }

  private static func commit(_ ready: [MetalTextSurface]) {
    committing += 1
    defer { committing -= 1 }
    let surfaces = settleZones(ready)
    var closings: [Closing] = []
    for surface in ordered(surfaces) {
      guard let finished = surface.closeTransaction() else { continue }
      closings.append(
        Closing(
          surface: surface, finished: finished,
          rewrapped: surface.settleWraps(surface.currentContent)))
    }
    let announcements = closings.map { $0.surface.settle($0.finished, rewrapped: $0.rewrapped) }
    for (closing, announcement) in zip(closings, announcements) {
      if let announcement { closing.surface.announce(announcement) }
    }
  }

  /// 確定する面 1 つ——閉じた取引と、折り返しを置き直したときの、置き直す前の縦の並び。
  private struct Closing {
    let surface: MetalTextSurface
    let finished: Transaction
    let rewrapped: RowLayout?
  }

  /// 確定する面 `ready` の絵の差し込みを今に合わせ、その間に確定を待ち始めた面を加えた、確定する面の列を返す。絵を問う・
  /// 入力欄の場を閉じる・相手の面の空きを揃える、の中で開いた取引は、同じ確定に入る。合わせた後に触れられた面は、もう
  /// 一度合わせる。
  private static func settleZones(_ ready: [MetalTextSurface]) -> [MetalTextSurface] {
    depth += 1
    defer { depth -= 1 }
    var surfaces = ready
    var settled = 0
    while true {
      for surface in surfaces[settled...] { surface.settleZones() }
      settled = surfaces.count
      surfaces += takeReady()
      guard settled == surfaces.count else { continue }
      let unsettled = surfaces.filter(\.zonesNeedSettling)
      guard !unsettled.isEmpty else { return surfaces }
      for surface in unsettled { surface.settleZones() }
    }
  }

  /// 面の列を、スクロールを共にする面どうしが続く順（先に結んだ面が先）に並べる。
  private static func ordered(_ surfaces: [MetalTextSurface]) -> [MetalTextSurface] {
    var result: [MetalTextSurface] = []
    for surface in surfaces where !result.contains(where: { $0 === surface }) {
      result += surface.scrollGroup.filter { member in
        surfaces.contains { $0 === member }
      }
    }
    return result
  }
}
