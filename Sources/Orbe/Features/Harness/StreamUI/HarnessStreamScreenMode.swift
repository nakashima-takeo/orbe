import Foundation

enum HarnessStreamScreenMode: Equatable {
  case statePanel(HarnessStatePanelKind)
  /// 0 ターン目ドラフト。全候補不可のときは入力欄と 3 CLI 溝を保ったまま上端にバナーを出す。
  case draft(banner: HarnessStreamBanner?)
  case stream(banner: HarnessStreamBanner?)

  var isStatePanel: Bool {
    if case .statePanel = self { return true }
    return false
  }

  var isDraft: Bool {
    if case .draft = self { return true }
    return false
  }

  var isStream: Bool {
    if case .stream = self { return true }
    return false
  }

  var banner: HarnessStreamBanner? {
    switch self {
    case .draft(let banner), .stream(let banner): banner
    case .statePanel: nil
    }
  }

  var hasBanner: Bool { banner != nil }
}
