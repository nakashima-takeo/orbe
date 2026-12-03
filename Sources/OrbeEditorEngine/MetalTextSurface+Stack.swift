import AppKit
import OrbeEditorCore

/// 面の並びへの載せ外し。面は同時に 1 つの置き場にだけ載る——並びに載せた面は面自身の置き場から外れ、並びから外すと面自身の
/// 置き場へ戻る。位置は置き場のもので、置き場を替えても付いて行かない。選択と undo は載せ外しで変わらない。
extension MetalTextSurface {
  /// 面の並びの置き場 `stack` に載せる（nil なら面自身の置き場へ戻す）。前の置き場で出す前の状態は、前の置き場から出して
  /// から移る。
  func move(to stack: SurfacePlace?) {
    guard stack !== stackPlace else { return }
    primarySite?.editor.finishComposition(.commit)
    place.flush()
    stackPlace = stack
    stackedLimits = nil
    bodySite.placeDidChange()
    for site in fields.values { site.placeDidChange() }
    let id = id
    let own = ownPlace.id
    RenderThread.shared.perform { renderer in
      if stack == nil { renderer.mount(id, on: own) } else { renderer.unmount(id) }
    }
    transact {
      arrangement.stacked = stack != nil
      let arrangement = arrangement
      write { $0.arrangement = arrangement }
    }
    if stack == nil {
      if let view = ownPlace.viewIfLoaded {
        view.stateDidChange()
      } else {
        viewStateDidChange(size: .zero, scale: scale, space: space, visible: false)
      }
    }
  }
}
