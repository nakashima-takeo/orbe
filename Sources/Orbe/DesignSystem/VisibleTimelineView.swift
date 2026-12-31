import AppKit
import SwiftUI

struct VisibleTimelineView<Schedule: TimelineSchedule, Content: View>: View {
  let schedule: Schedule
  let monitorsVisibility: Bool
  let content: (Date) -> Content

  @State private var isVisible = false

  init(
    _ schedule: Schedule, monitorsVisibility: Bool = true,
    @ViewBuilder content: @escaping (Date) -> Content
  ) {
    self.schedule = schedule
    self.monitorsVisibility = monitorsVisibility
    self.content = content
  }

  var body: some View {
    let isPaused = monitorsVisibility && !isVisible
    TimelineView(PausableSchedule(base: schedule, isPaused: isPaused)) { content($0.date) }
      .background {
        if monitorsVisibility {
          VisibilityReader { isVisible = $0 }
            .onDisappear { isVisible = false }
        }
      }
  }
}

private struct PausableSchedule<Base: TimelineSchedule>: TimelineSchedule {
  let base: Base
  let isPaused: Bool

  func entries(from start: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
    let entries = base.entries(from: start, mode: mode)
    return isPaused ? AnySequence(entries.prefix(1)) : AnySequence(entries)
  }
}

private struct VisibilityReader: NSViewRepresentable {
  let onChange: (Bool) -> Void

  func makeNSView(context: Context) -> VisibilityReaderView { VisibilityReaderView() }
  func updateNSView(_ view: VisibilityReaderView, context: Context) { view.onChange = onChange }
}

final class VisibilityReaderView: NSView {
  fileprivate var onChange: ((Bool) -> Void)?
  private var isShown = false

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    let center = NotificationCenter.default
    let name = NSWindow.didChangeOcclusionStateNotification
    center.removeObserver(self, name: name, object: nil)
    if let window {
      center.addObserver(self, selector: #selector(sync), name: name, object: window)
    }
    sync()
  }

  override func viewDidHide() {
    super.viewDidHide()
    sync()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    sync()
  }

  @objc private func sync() {
    let shown = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
    guard shown != isShown else { return }
    isShown = shown
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      onChange?(isShown)
    }
  }
}
