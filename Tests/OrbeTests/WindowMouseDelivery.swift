import AppKit
import OrbeTestSupport
import XCTest

extension OrbeTestCase {
  /// 窓座標（原点は左下）の点を、アプリの配送の口（`NSApp.sendEvent`）から押して離す。ローカルのイベントの監視も本物と
  /// 同じく見る。マウスは並んだ窓にしか届かないので、窓は `placeOffscreen` で並べておく。`clickCount` は何回目の押下か
  /// （2 ならダブルクリックの 2 回目）。イベントは今の時刻を持つ（SwiftUI のジェスチャーとホバーは時刻 0 のイベントを取りこぼす）。
  ///
  /// 押下の配送中に文字部品（入力欄、`.textSelection(.enabled)` の付いた選べる文字）が追跡ループへ入り、
  /// `NSApplication.nextEvent(matching:until:inMode:dequeue:)` で離すイベントを `dequeue: true` のブロッキング待機
  /// （`expiration` が現在より未来）するときに限り、その呼び出し口から作った離すイベントそのものを 1 回だけ直接返す
  /// （`PendingMouseRelease`）。`dequeue: false` のブロッキング peek は対象外で元実装へ通すため、将来使う部品が
  /// 増えない前提とする。
  /// 追跡ループが消費しなかった場合は、本番の `NSApp.run()` と同じくランループ 1 周の境界（`pumpMainOnce`）を
  /// 挟んでから同じ離すイベントを `NSApp.sendEvent` で配る（押下で生じた `CATransaction`・SwiftUI 更新を離上の前に反映させる）。
  /// OS のイベントキューを経由させずに手元の `NSEvent` を渡すため、macOS 26 でキュー経由時に生じる
  /// 離すイベントの欠落や画面外ウィンドウの座標置換を避けられる。
  /// 一方で OS のイベントキューを経由しないため、`deliverClick` 全体で `NSApp.currentEvent` は更新されず直前のイベントが残る
  /// （`NSApp.currentEvent` に依存する検証では別途設定が必要）。
  /// テストが押して離すを `NSApp.sendEvent` で送るのは、この関数と `deliverRightClick` だけにする（`.swiftlint.yml` の
  /// `test_mouse_delivery`）。
  func deliverClick(
    at location: NSPoint, in window: NSWindow, clickCount: Int = 1,
    modifierFlags: NSEvent.ModifierFlags = [],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard window.isVisible else {
      return XCTFail("マウスは並んだ窓にしか届かない。先に placeOffscreen で並べる", file: file, line: line)
    }
    let now = ProcessInfo.processInfo.systemUptime
    let eventNumber = MouseEventNumber.next()
    let make = { (type: NSEvent.EventType) in
      NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: modifierFlags,
        timestamp: now, windowNumber: window.windowNumber,
        context: nil, eventNumber: eventNumber, clickCount: clickCount,
        pressure: type == .leftMouseDown ? 1 : 0)!
    }
    let up = make(.leftMouseUp)
    let consumed = PendingMouseRelease.whileSending(up) {
      NSApp.sendEvent(make(.leftMouseDown))
    }
    if !consumed {
      pumpMainOnce()
      NSApp.sendEvent(up)
    }
  }

  /// 窓座標（原点は左下）の点を、アプリの配送の口から右ボタンで押して離す。窓は `placeOffscreen` で並べておく。メニューの
  /// 出る点には使わない（OS のメニューが画面に出て、閉じるまで押下の配送から戻らない）。
  func deliverRightClick(
    at location: NSPoint, in window: NSWindow,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    guard window.isVisible else {
      return XCTFail("マウスは並んだ窓にしか届かない。先に placeOffscreen で並べる", file: file, line: line)
    }
    let eventNumber = MouseEventNumber.next()
    for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
      let made = NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: eventNumber, clickCount: 1,
        pressure: type == .rightMouseDown ? 1 : 0)
      // 作ったままではボタンの番号が 0 で、SwiftUI が左クリックとして扱う。
      let event = try XCTUnwrap(made?.cgEvent, file: file, line: line)
      event.setIntegerValueField(.mouseEventButtonNumber, value: 1)
      NSApp.sendEvent(try XCTUnwrap(NSEvent(cgEvent: event), file: file, line: line))
    }
  }
}

/// 押下の配送中だけ `NSApplication.nextEvent(matching:until:inMode:dequeue:)` を差し替え、
/// 追跡ループの `dequeue: true` のブロッキング待機（`expiration` が現在より未来）に限り、保留中の離すイベントを
/// 1 回だけオンデマンド供給する。`dequeue: false` のブロッキング peek は元実装へ通す。
/// ライフサイクルは `FirstMouse`（`OffscreenWindowPlacement.swift`）と同じく参照カウントで復元する。
private enum PendingMouseRelease {
  private typealias NextEventIMP =
    @convention(c) (AnyObject, Selector, UInt64, NSDate?, NSString?, Bool) -> NSEvent?
  private typealias NextEventBlock =
    @convention(block) (AnyObject, UInt64, NSDate?, NSString?, Bool) -> NSEvent?

  private nonisolated(unsafe) static var depth = 0
  private nonisolated(unsafe) static var original: IMP?
  private nonisolated(unsafe) static var pending: NSEvent?

  private static let selector = #selector(NSApplication.nextEvent(matching:until:inMode:dequeue:))

  private static var method: Method {
    class_getInstanceMethod(NSApplication.self, selector)!
  }

  /// `body` の実行中に `release` を供給可能にし、消費されたかを返す。
  static func whileSending(_ release: NSEvent, body: () -> Void) -> Bool {
    let previous = pending
    pending = release
    begin()
    defer {
      end()
      pending = previous
    }
    body()
    return pending == nil
  }

  private static func begin() {
    depth += 1
    guard depth == 1 else { return }
    let selector = Self.selector
    let originalIMP = method_getImplementation(method)
    let originalFn = unsafeBitCast(originalIMP, to: NextEventIMP.self)
    let block: NextEventBlock = { app, mask, expiration, mode, dequeue in
      if let release = takeIfMatching(mask: mask, expiration: expiration, dequeue: dequeue) {
        return release
      }
      return originalFn(app, selector, mask, expiration, mode, dequeue)
    }
    original = method_setImplementation(method, imp_implementationWithBlock(block))
  }

  private static func end() {
    depth -= 1
    guard depth == 0, let original else { return }
    imp_removeBlock(method_setImplementation(method, original))
    self.original = nil
  }

  private static func takeIfMatching(
    mask: UInt64, expiration: NSDate?, dequeue: Bool
  ) -> NSEvent? {
    guard Thread.isMainThread,
      let release = pending,
      dequeue,
      (mask & NSEvent.EventTypeMask.leftMouseUp.rawValue) != 0,
      let expiration,
      expiration.timeIntervalSinceNow > 0
    else { return nil }
    pending = nil
    return release
  }
}

/// クリック（押下と離上の組）ごとに単調増加する `NSEvent.eventNumber` を発行する。
private enum MouseEventNumber {
  private nonisolated(unsafe) static var current = 0

  static func next() -> Int {
    current += 1
    return current
  }
}
