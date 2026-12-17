import AppKit
import OrbeEditorCore

/// 面の取引をまとめて確定する 1 か所。確定の単位は、整合の単位——相手どうしの 2 面と、載せる側が 1 つの操作に
/// まとめた面——で、面 1 枚ではない。
///
/// - 相手どうしの 2 面は、取引を共にする: 片方の面の取引が進んでいる間に、もう片方の面で開いた取引は、その取引の
///   終わりまで確定を待ち、2 面は一緒に確定する。
/// - 載せる側は、いくつかの面への操作（view の枠の変更を含む）を `perform` で 1 つにまとめられる: 中で触れた面は（閉じた
///   面を除き）、どれも一番外側の `perform` の終わりに確定する。
///
/// 確定は、決まった順で行う——キャレットが畳んだ行に入ったことを知らせ、絵の差し込みを今に合わせる（載せる側を呼ぶ。その中で
/// 開いた取引は、同じ確定に入る）→ 各面の折り返しを写しと幅に揃える（相手どうしの 2 面は、折り返すかが揃う）→ 相手どうしの
/// 2 面の、対の項目の高さを揃える → 各面の位置と範囲と材料の書き込みを決める → 最後に、各面が載せる側と入力の仕組みへ
/// 知らせる。折り返しを揃えてから知らせるまでの間は、面の外を呼ばない。知らせへの反応で開く取引は、次の確定になる。相手の
/// 面は、取引の中で触れられていなくても、折り返すかか対の高さが変われば、同じ確定に入る。
@MainActor
enum SurfaceTransactions {
  /// `perform` の入れ子の深さ（確定が絵の差し込みを合わせている間も 1 つ深い）。
  private static var depth = 0
  /// 一番外側の `transact` が進んでいる面の数。
  private static var running = 0
  /// 一番外側の `transact` が終わり、確定を待っている面（弱く持つ——確定を待つ間に手放された面は、閉じた面と同じに
  /// 確定しない）。
  private static var held: [HeldSurface] = []
  /// 確定の後に行う仕事（積んだ順）と、進んでいる確定の数。
  private static var followUps: [() -> Void] = []
  private static var committing = 0

  /// `body` の中で触れた面を（閉じた面を除き）、`body` の終わりにまとめて確定する（入れ子なら、一番外側の終わり）。`then`
  /// は、その確定の後に行う仕事。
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
    guard !surface.isClosed else {
      surface.discardTransaction()
      return settle()
    }
    if depth == 0, nothingHeld, surface.partner == nil, commitAlone(surface) {
      return runFollowUps()
    }
    surface.transaction?.held = true
    held.append(HeldSurface(surface: surface))
    settle()
  }

  /// 閉じた面 `surface` の、確定を待っている取引を捨てる。
  static func forget(_ surface: MetalTextSurface) {
    guard surface.transaction?.held == true else { return }
    held.removeAll { $0.surface == nil || $0.surface === surface }
    surface.discardTransaction()
  }

  /// 確定できる面を確定し、進んでいる取引も確定も無くなったら、確定の後の仕事を行う。
  private static func settle() {
    guard depth == 0 else { return }
    let ready = takeReady()
    if !ready.isEmpty { commit(ready) }
    runFollowUps()
  }

  /// 進んでいる取引も確定も無ければ、確定の後の仕事を行う。
  private static func runFollowUps() {
    guard running == 0, nothingHeld, committing == 0 else { return }
    while !followUps.isEmpty { followUps.removeFirst()() }
  }

  /// 確定の単位が面 1 枚（相手を持たず、まとめた操作の外に居る面）なら、その面だけを確定して true——`commit` と
  /// 同じ順を、面の列を作らずに行う（打鍵のたびに通る道）。絵の差し込みを合わせる間に、確定を待つ面ができたか、合わせ直しが
  /// 残ったか、相手を持ち始めたなら false（まとめて確定する道が、続きを行う）。
  private static func commitAlone(_ surface: MetalTextSurface) -> Bool {
    committing += 1
    defer { committing -= 1 }
    depth += 1
    surface.settleFoldEntry()
    surface.settleZones()
    depth -= 1
    guard nothingHeld, !surface.zonesNeedSettling, surface.partner == nil,
      let finished = surface.closeTransaction()
    else { return false }
    let rewrapped = surface.settleWraps(surface.currentContent)
    if finished.leftPartner, rewrapped == nil { surface.rows.resetItemHeights() }
    let shown = StackShownCache()
    if let announcement = surface.settle(
      finished, rewrapped: rewrapped, partner: nil, shown: shown)
    {
      surface.announce(announcement, shown: shown)
    }
    return true
  }

  /// 確定を待っている面が無い（手放された面は数えない）。
  private static var nothingHeld: Bool { !held.contains { $0.surface != nil } }

  /// 確定を待っている面のうち、相手の面の取引が進んでいないもの。
  private static func takeReady() -> [MetalTextSurface] {
    let ready = held.compactMap(\.surface).filter { surface in
      surface.pairGroup.allSatisfy { $0.transaction?.held ?? true }
    }
    guard !ready.isEmpty else { return [] }
    held.removeAll { entry in
      entry.surface.map { surface in ready.contains { $0 === surface } } ?? true
    }
    return ready
  }

  /// 確定を待っている面を弱く持つ箱。
  private struct HeldSurface {
    weak var surface: MetalTextSurface?
  }

  private static func commit(_ ready: [MetalTextSurface]) {
    committing += 1
    defer { committing -= 1 }
    var surfaces = settleZones(ready)
    // 相手の面の字の量が変わって、折り返すかが変わる面を加える。
    for surface in surfaces {
      guard let partner = surface.partner, partner.transaction == nil, partner.wrappingIsStale
      else { continue }
      partner.openTransaction()
      surfaces.append(partner)
    }
    var closings: [Closing] = []
    for surface in ordered(surfaces) {
      guard let finished = surface.closeTransaction() else { continue }
      closings.append(
        Closing(
          surface: surface, finished: finished,
          rewrapped: surface.settleWraps(surface.currentContent)))
    }
    pair(&closings)
    let shown = StackShownCache()
    let announcements = closings.map { closing in
      closing.surface.settle(
        closing.finished, rewrapped: closing.rewrapped, partner: closing.partner, shown: shown)
    }
    for (closing, announcement) in zip(closings, announcements) {
      if let announcement { closing.surface.announce(announcement, shown: shown) }
    }
  }

  /// 確定する面 1 つ——閉じた取引、折り返しを置き直したときの置き直す前の縦の並び、相手の面の
  /// 取引の前と今の縦の並び（対を揃えた後に置く）。
  private struct Closing {
    let surface: MetalTextSurface
    var finished: Transaction
    let rewrapped: RowLayout?

    /// 取引の中で、見えている先頭の所を保つ起点になる並びを持つ（差し込みの高さか、全部の行の折り返しが変わった）。
    var isAnchored: Bool { finished.anchor != nil || rewrapped != nil }
    var partner: PartnerRows?
  }

  /// 相手どうしの 2 面の、対の項目の高さを揃える（組ごとに 1 回）。取引の無かった相手の面は、高さが変われば、
  /// 確定する面に加える。片方の面が、見えている先頭の所を保つ起点を持つなら、揃えて高さが変わっただけのもう片方の面も、
  /// 揃える前の並びを起点にして保つ（前の確定で決めて、まだ出していないずらしを、同じ並びの変化の分だけ直す）。面自身の
  /// 編集で対の高さが変わっただけの確定では、どちらの面も保たない。相手を失った面（相手が閉じたか、相手の関係が外れた）は、
  /// 項目の高さを段の数へ戻す。
  private static func pair(_ closings: inout [Closing]) {
    for index in closings.indices {
      let surface = closings[index].surface
      let finished = closings[index].finished
      guard let partner = surface.partner else {
        if finished.leftPartner, closings[index].rewrapped == nil {
          surface.rows.resetItemHeights()
        }
        continue
      }
      let other = closings.firstIndex { $0.surface === partner }
      // 組は、先に出てきた面の番で 1 回だけ揃える。
      if let other, other < index { continue }
      let before = (surface.rows, partner.rows)
      surface.pair(
        with: partner,
        changes: (changes(closings[index]), other.map { changes(closings[$0]) } ?? Unpaired()))
      closings[index].partner = PartnerRows(
        before: other.map { origin(closings[$0], before.1) } ?? before.1, now: partner.rows)
      let mine = PartnerRows(before: origin(closings[index], before.0), now: surface.rows)
      let anchored = closings[index].isAnchored
      if let other {
        closings[other].partner = mine
        if closings[other].isAnchored, !anchored, surface.rows.version != before.0.version {
          closings[index].finished.anchor = before.0
        }
        if anchored, !closings[other].isAnchored, partner.rows.version != before.1.version {
          closings[other].finished.anchor = before.1
        }
      } else if partner.rows.version != before.1.version {
        partner.openTransaction()
        if var finished = partner.closeTransaction() {
          if anchored { finished.anchor = before.1 }
          closings.append(
            Closing(surface: partner, finished: finished, rewrapped: nil, partner: mine))
        }
      }
    }
  }

  /// 確定する面の、取引の中の変化——全部の行を折り返し直したか、折り返しを外したなら、全部。
  private static func changes(_ closing: Closing) -> Unpaired {
    var unpaired = closing.finished.unpaired
    if closing.rewrapped != nil { unpaired.all = true }
    return unpaired
  }

  /// 確定する面の、取引の前の縦の並び（`paired` は、対を揃える直前の並び）。
  private static func origin(_ closing: Closing, _ paired: RowLayout) -> RowLayout {
    closing.finished.anchor ?? closing.rewrapped ?? paired
  }

  /// 確定する面 `ready` の、キャレットが畳んだ行に入ったことを知らせ、絵の差し込みを今に合わせ、その間に確定を待ち始めた面を
  /// 加えた、確定する面の列を返す。畳みの知らせ、絵を問う処理、入力欄の場を閉じる処理、相手の面の空きを揃える処理のどれかの
  /// 中で開いた取引は、同じ確定に入る。合わせた後に触れられた面は、もう
  /// 一度合わせる。
  private static func settleZones(_ ready: [MetalTextSurface]) -> [MetalTextSurface] {
    depth += 1
    defer { depth -= 1 }
    var surfaces = ready
    var settled = 0
    while true {
      for surface in surfaces[settled...] {
        surface.settleFoldEntry()
        surface.settleZones()
      }
      settled = surfaces.count
      surfaces += takeReady()
      guard settled == surfaces.count else { continue }
      let unsettled = surfaces.filter(\.zonesNeedSettling)
      guard !unsettled.isEmpty else { return surfaces }
      for surface in unsettled { surface.settleZones() }
    }
  }

  /// 面の列を、相手どうしの面が続く順（先に結んだ面が先）に並べる。
  private static func ordered(_ surfaces: [MetalTextSurface]) -> [MetalTextSurface] {
    var result: [MetalTextSurface] = []
    for surface in surfaces where !result.contains(where: { $0 === surface }) {
      result += surface.pairGroup.filter { member in
        surfaces.contains { $0 === member }
      }
    }
    return result
  }
}
