import SwiftUI

@Observable final class ChromeTranslucency {
  private(set) var effectiveOpacity: CGFloat
  private(set) var translucent: Bool
  private(set) var blur: Bool

  init(effectiveOpacity: CGFloat = 1, translucent: Bool = false, blur: Bool = false) {
    self.effectiveOpacity = effectiveOpacity
    self.translucent = translucent
    self.blur = blur
  }

  struct State: Equatable {
    var effectiveOpacity: CGFloat
    var translucent: Bool
    var blur: Bool
  }

  static func resolve(percent: Int, isFullScreen: Bool, blur: Bool) -> State {
    let translucent = WindowController.shouldBeTranslucent(
      percent: percent, isFullScreen: isFullScreen)
    return State(
      effectiveOpacity: translucent ? CGFloat(percent) / 100 : 1, translucent: translucent,
      blur: translucent ? blur : false)
  }

  func update(percent: Int, isFullScreen: Bool, blur: Bool) {
    let s = Self.resolve(percent: percent, isFullScreen: isFullScreen, blur: blur)
    effectiveOpacity = s.effectiveOpacity
    translucent = s.translucent
    self.blur = s.blur
  }

  var baseFill: Color { Color.theme.bgBase.opacity(effectiveOpacity) }

  var additiveBase: Color { Color.theme.bgBase.opacity(translucent ? effectiveOpacity : 0) }
}

private struct ChromeTranslucencyKey: EnvironmentKey {
  static let defaultValue = ChromeTranslucency()
}

extension EnvironmentValues {
  var chromeTranslucency: ChromeTranslucency {
    get { self[ChromeTranslucencyKey.self] }
    set { self[ChromeTranslucencyKey.self] = newValue }
  }
}
