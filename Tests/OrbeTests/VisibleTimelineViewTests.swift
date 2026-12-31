import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class VisibleTimelineViewTests: OrbeTestCase {
  private var dates: [Date] = []
  private var frames = 0

  func testDisabledMonitoringOmitsTheReaderAndKeepsTheScheduleWhileOccluded() {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: .borderless,
      backing: .buffered, defer: false)
    func timeline(monitorsVisibility: Bool) -> some View {
      VisibleTimelineView(.animation, monitorsVisibility: monitorsVisibility) { self.mark($0) }
    }
    func hasReader(_ view: NSView) -> Bool {
      view is VisibilityReaderView || view.subviews.contains(where: hasReader)
    }
    window.isUnoccluded = false
    let host = NSHostingView(rootView: timeline(monitorsVisibility: false))
    window.contentView = host
    defer { window.contentView = nil }
    pumpMain(until: { Set(dates).count >= 3 }, "監視が無効な間は遮蔽中も時刻が進む")
    XCTAssertFalse(hasReader(host))

    host.rootView = timeline(monitorsVisibility: true)
    flush(window)
    XCTAssertTrue(hasReader(host))
    host.rootView = timeline(monitorsVisibility: false)
    flush(window)
    XCTAssertFalse(hasReader(host))
  }

  func testUpdatesStopWhenMonitoringResumesWhileOccluded() {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: .borderless,
      backing: .buffered, defer: false)
    func timeline(monitorsVisibility: Bool) -> some View {
      VisibleTimelineView(.animation, monitorsVisibility: monitorsVisibility) { self.mark($0) }
        .background { frameCounter }
    }
    window.isUnoccluded = true
    let host = NSHostingView(rootView: timeline(monitorsVisibility: true))
    window.contentView = host
    defer { window.contentView = nil }
    pumpMain(until: { Set(dates).count >= 3 }, "表示監視中の時刻の更新")

    host.rootView = timeline(monitorsVisibility: false)
    flush(window)
    window.isUnoccluded = false
    let occluded = dates.count
    pumpMain(until: { dates.count > occluded + 3 }, "監視無効時の遮蔽中の更新")

    host.rootView = timeline(monitorsVisibility: true)
    assertStopped("監視再開時にウィンドウが遮蔽されている")

    let stopped = dates.count
    window.isUnoccluded = true
    pumpMain(until: { dates.count > stopped + 3 }, "再表示後の時刻の更新")
  }

  func testUpdatesStopWhileUnseenAndResumeAtTheCurrentTime() {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: .borderless,
      backing: .buffered, defer: false)
    let schedules: [(String, AnyView)] = [
      ("animation", AnyView(VisibleTimelineView(.animation) { self.mark($0) })),
      ("periodic", AnyView(VisibleTimelineView(.periodic(from: .now, by: 0.02)) { self.mark($0) })),
    ]
    for (name, view) in schedules {
      let host = NSHostingView(rootView: HStack { view }.background { frameCounter })
      let container = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 40))
      host.frame = container.bounds
      container.addSubview(host)
      window.isUnoccluded = false
      window.contentView = container
      assertStopped("\(name): 載せた時点で見えていない")

      let changes: [(String, (Bool) -> Void)] = [
        ("ウィンドウ", { window.isUnoccluded = $0 }),
        ("ビュー", { container.isHidden = !$0 }),
      ]
      for (what, show) in changes {
        window.isUnoccluded = true
        let running = dates.count
        pumpMain(until: { dates.count > running + 3 }, "前提: \(name): 見えている間は更新が続く")
        show(false)
        assertStopped("\(name): \(what)が見えない")
        let shownAt = Date()
        show(true)
        let count = dates.count
        pumpMain(
          until: { dates.count > count + 3 }, "\(name): \(what)が見えても、更新が再開しない")
        // TimelineView は、再開した直後だけ、周期の区切りにそろえた shownAt より前の時刻を渡すことがある。
        XCTAssertTrue(
          dates.dropFirst(count + 3).allSatisfy { $0 >= shownAt },
          "\(name): \(what)が見えた後、止めた時点の続きから動く")
      }
    }
  }

  private var frameCounter: some View {
    TimelineView(.animation) { context in self.countFrame(context.date) }
  }

  private func mark(_ date: Date) -> some View {
    dates.append(date)
    return Color.clear.frame(width: 10, height: 10).opacity(date.timeIntervalSince1970 > 0 ? 1 : 0)
  }

  private func countFrame(_ date: Date) -> some View {
    frames += 1
    return Color.clear.id(date)
  }

  private func assertStopped(_ message: String, file: StaticString = #filePath, line: UInt = #line)
  {
    awaitFrames(10, message, file: file, line: line)
    let count = dates.count
    awaitFrames(30, message, file: file, line: line)
    XCTAssertEqual(dates.count, count, "\(message)のに、更新が続く", file: file, line: line)
  }

  private func awaitFrames(
    _ count: Int, _ message: String, file: StaticString, line: UInt
  ) {
    let end = frames + count
    pumpMain(until: { frames >= end }, "前提: 画面の更新が進む（\(message)）", file: file, line: line)
  }
}
