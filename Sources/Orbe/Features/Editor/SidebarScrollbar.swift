import AppKit
import OrbeEditorCore
import SwiftUI

enum SidebarScrollbar {
  struct Visibility {
    let hideDelay: Double
    private(set) var hovering = false
    private(set) var dragging = false
    private var position: CGFloat?
    private var lastChange = -Double.infinity
    private var lastRelease = -Double.infinity

    init(hideDelay: Double = Theme.Motion.editorScrollbarHideDelay) {
      self.hideDelay = hideDelay
    }

    mutating func hover(_ hovering: Bool, at time: Double) {
      if self.hovering && !hovering { lastRelease = time }
      self.hovering = hovering
    }

    mutating func drag(_ dragging: Bool, at time: Double) {
      if self.dragging && !dragging { lastRelease = time }
      self.dragging = dragging
    }

    mutating func scroll(to position: CGFloat, at time: Double) {
      if let last = self.position, last != position { lastChange = time }
      self.position = position
    }

    func isShown(at time: Double) -> Bool {
      hovering || dragging || isRecent(at: time)
    }

    func hidesAt(_ time: Double) -> Double? {
      isRecent(at: time) && !hovering && !dragging ? lastChange + hideDelay : nil
    }

    private func isRecent(at time: Double) -> Bool {
      lastChange > lastRelease && time < lastChange + hideDelay
    }
  }

  struct Metrics {
    var position: CGFloat
    var total: CGFloat
    var visible: CGFloat

    var geometry: ScrollbarGeometry {
      let position = min(max(0, position), max(0, total - visible))
      return ScrollbarGeometry(
        visible: visible, total: total, position: position, trackLength: visible)
    }
  }

  static var now: Double { ProcessInfo.processInfo.systemUptime }

  static func thumbColor(pointerOver: Bool, dragging: Bool) -> NSColor {
    if dragging { return Theme.Color.editorScrollbarSliderActive }
    return pointerOver ? Theme.Color.editorScrollbarSliderHover : Theme.Color.editorScrollbarSlider
  }

  static func fadeDuration(toShown shown: Bool, reduceMotion: Bool) -> Double {
    if reduceMotion { return 0 }
    return shown ? Theme.Motion.editorSliderFadeIn : Theme.Motion.editorScrollbarFadeOut
  }
}

extension View {
  func sidebarScrollContent(id: some Hashable) -> some View {
    self.id(id).background {
      GeometryReader { geometry in
        Color.clear.preference(
          key: SidebarScrollContentFrame.self, value: geometry.frame(in: .scrollView))
      }
    }
  }

  func sidebarScrollbar(_ proxy: ScrollViewProxy, contentID: some Hashable) -> some View {
    modifier(SidebarScrollbarOverlay(proxy: proxy, contentID: AnyHashable(contentID)))
  }
}

private struct SidebarScrollContentFrame: PreferenceKey {
  static let defaultValue: CGRect? = nil
  static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
    value = nextValue() ?? value
  }
}

private struct SidebarScrollbarOverlay: ViewModifier {
  let proxy: ScrollViewProxy
  let contentID: AnyHashable
  @State private var content: CGRect?
  @State private var size: CGSize = .zero
  @State private var visibility = SidebarScrollbar.Visibility()
  @State private var shown = false
  @State private var hidesAt: Double?
  @State private var pointer: CGPoint?
  @State private var grab: ScrollbarGeometry?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let space = "sidebarScrollbar"

  private var metrics: SidebarScrollbar.Metrics {
    SidebarScrollbar.Metrics(
      position: -(content?.minY ?? 0), total: content?.height ?? 0, visible: size.height)
  }

  private var thumbRect: CGRect {
    let geometry = metrics.geometry
    guard geometry.isNeeded else { return .null }
    let width = Theme.Layout.editorSidebarScrollbar
    return CGRect(
      x: size.width - width, y: geometry.sliderPosition, width: width,
      height: geometry.sliderLength)
  }

  private var pointerOverThumb: Bool {
    pointer.map(thumbRect.contains) ?? false
  }

  func body(content view: Content) -> some View {
    view
      .onPreferenceChange(SidebarScrollContentFrame.self) { frame in
        guard let frame else { return }
        content = frame
        visibility.scroll(to: -frame.minY, at: SidebarScrollbar.now)
        refresh()
      }
      .onGeometryChange(for: CGSize.self, of: \.size) { size in
        self.size = size
        refresh()
      }
      .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
        switch phase {
        case .active(let location): point(at: location)
        case .ended: point(at: nil)
        }
      }
      .highPriorityGesture(
        drag(from: metrics.geometry),
        including: grab != nil || (shown && pointerOverThumb) ? .all : .subviews
      )
      .overlay(alignment: .topTrailing) { thumb }
      .coordinateSpace(.named(Self.space))
      .task(id: hidesAt) {
        guard let hidesAt else { return }
        do {
          try await Task.sleep(for: .seconds(max(0, hidesAt - SidebarScrollbar.now)))
        } catch { return }
        refresh()
      }
  }

  @ViewBuilder private var thumb: some View {
    let geometry = metrics.geometry
    if geometry.isNeeded {
      Rectangle()
        .fill(
          Color(
            nsColor: SidebarScrollbar.thumbColor(
              pointerOver: pointerOverThumb, dragging: grab != nil))
        )
        .frame(width: Theme.Layout.editorSidebarScrollbar, height: geometry.sliderLength)
        .offset(y: geometry.sliderPosition)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(false)
    }
  }

  private func point(at location: CGPoint?) {
    pointer = location
    let inside = location != nil
    guard inside != visibility.hovering else { return }
    visibility.hover(inside, at: SidebarScrollbar.now)
    refresh()
  }

  private func drag(from geometry: ScrollbarGeometry) -> some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
      .onChanged { value in
        if grab == nil {
          grab = geometry
          visibility.drag(true, at: SidebarScrollbar.now)
          refresh()
        }
        guard let grab, value.translation.height != 0 else { return }
        let position = grab.position(afterDragging: value.translation.height)
        proxy.scrollTo(
          contentID, anchor: UnitPoint(x: 0, y: position / max(1, grab.maxPosition)))
      }
      .onEnded { value in
        grab = nil
        visibility.drag(false, at: SidebarScrollbar.now)
        point(at: CGRect(origin: .zero, size: size).contains(value.location) ? value.location : nil)
        refresh()
      }
  }

  private func refresh() {
    let now = SidebarScrollbar.now
    let next = visibility.isShown(at: now) && metrics.geometry.isNeeded
    if next != shown {
      let duration = SidebarScrollbar.fadeDuration(toShown: next, reduceMotion: reduceMotion)
      withAnimation(.linear(duration: duration)) { shown = next }
    }
    hidesAt = visibility.hidesAt(now)
  }
}
