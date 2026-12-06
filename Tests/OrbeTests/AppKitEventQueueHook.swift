import AppKit

/// `NSApplication` のイベントキュー操作を一時フックし、`via=pub/priv` 呼び分けと引数を記録する（副作用なし）。
enum AppKitEventQueueHook {
  struct NextCall {
    let via: String
    let mask: UInt64
    let expiration: Date?
    let calledAt: Date
    let mode: String?
    let dequeue: Bool
    let returned: NSEvent?
    let stack: [String]
  }

  private struct Swizzle {
    let method: Method
    let original: IMP
    let installed: IMP

    func restore() {
      _ = method_setImplementation(method, original)
      imp_removeBlock(installed)
    }
  }

  private typealias NextFn =
    @convention(c) (AnyObject, Selector, UInt64, NSDate?, NSString?, Bool) -> NSEvent?
  private typealias NextBlock =
    @convention(block) (AnyObject, UInt64, NSDate?, NSString?, Bool) -> NSEvent?
  private typealias DiscardFn = @convention(c) (AnyObject, Selector, UInt64, NSEvent?) -> Void
  private typealias PostFn = @convention(c) (AnyObject, Selector, NSEvent, Bool) -> Void

  private nonisolated(unsafe) static var isInstalled = false
  private nonisolated(unsafe) static var isTracing = false
  private nonisolated(unsafe) static var isInsideHook = false
  private nonisolated(unsafe) static var inPublicNext = false
  private nonisolated(unsafe) static var privateFiredInPublic = false
  private nonisolated(unsafe) static var pubNextSwizzle: Swizzle?
  private nonisolated(unsafe) static var privNextSwizzle: Swizzle?
  private nonisolated(unsafe) static var discardSwizzle: Swizzle?
  private nonisolated(unsafe) static var postSwizzle: Swizzle?
  private(set) nonisolated(unsafe) static var installedNextSelectorName = "none"

  private nonisolated(unsafe) static var onNext: ((NextCall) -> Void)?
  private nonisolated(unsafe) static var onDiscard: ((UInt64, NSEvent?, [String]) -> Void)?
  private nonisolated(unsafe) static var onPost: ((NSEvent, Bool) -> Void)?

  static func currentIMPs() -> [String: IMP] {
    let sels = [
      "_nextEventMatchingEventMask:untilDate:inMode:dequeue:",
      "nextEventMatchingMask:untilDate:inMode:dequeue:",
      "discardEventsMatchingMask:beforeEvent:",
      "postEvent:atStart:",
    ]
    var map: [String: IMP] = [:]
    for name in sels {
      if let m = class_getInstanceMethod(NSApplication.self, NSSelectorFromString(name)) {
        map[name] = method_getImplementation(m)
      }
    }
    return map
  }

  static func withTracing(_ body: () -> Void) {
    let previous = isTracing
    isTracing = true
    defer { isTracing = previous }
    body()
  }

  static func clearCallbacks() {
    (onNext, onDiscard, onPost) = (nil, nil, nil)
  }

  static func install(
    onNext: @escaping (NextCall) -> Void,
    onDiscard: @escaping (UInt64, NSEvent?, [String]) -> Void,
    onPost: @escaping (NSEvent, Bool) -> Void
  ) {
    self.onNext = onNext
    self.onDiscard = onDiscard
    self.onPost = onPost
    guard !isInstalled else { return }
    installNext()
    installDiscard()
    installPost()
    isInstalled = true
  }

  static func uninstall() {
    (isTracing, isInsideHook, inPublicNext, privateFiredInPublic) = (false, false, false, false)
    clearCallbacks()
    guard isInstalled else { return }
    postSwizzle?.restore()
    discardSwizzle?.restore()
    pubNextSwizzle?.restore()
    privNextSwizzle?.restore()
    (postSwizzle, discardSwizzle, pubNextSwizzle, privNextSwizzle) = (nil, nil, nil, nil)
    isInstalled = false
  }

  private static func installNext() {
    installPrivateNext()
    installPublicNext()
    installedNextSelectorName =
      switch (pubNextSwizzle != nil, privNextSwizzle != nil) {
      case (true, true): "pub+priv"
      case (true, false): "pub-only"
      case (false, true): "priv-only"
      case (false, false): "missing"
      }
  }

  private static func installPrivateNext() {
    let privSel = NSSelectorFromString("_nextEventMatchingEventMask:untilDate:inMode:dequeue:")
    guard let privMethod = class_getInstanceMethod(NSApplication.self, privSel) else { return }
    let orig = method_getImplementation(privMethod)
    let block: NextBlock = { obj, mask, exp, mode, deq in
      let calledAt = Date()
      let via = Thread.isMainThread && inPublicNext ? "pub" : "priv"
      if Thread.isMainThread && inPublicNext { privateFiredInPublic = true }
      let event = unsafeBitCast(orig, to: NextFn.self)(obj, privSel, mask, exp, mode, deq)
      emitNext {
        NextCall(
          via: via, mask: mask, expiration: exp as Date?, calledAt: calledAt,
          mode: mode as String?, dequeue: deq, returned: event,
          stack: Array(Thread.callStackSymbols.prefix(15)))
      }
      return event
    }
    let imp = imp_implementationWithBlock(block)
    privNextSwizzle = Swizzle(
      method: privMethod, original: method_setImplementation(privMethod, imp), installed: imp)
  }

  private static func installPublicNext() {
    let pubSel = #selector(NSApplication.nextEvent(matching:until:inMode:dequeue:))
    guard let pubMethod = class_getInstanceMethod(NSApplication.self, pubSel) else { return }
    let orig = method_getImplementation(pubMethod)
    let hasPriv = privNextSwizzle != nil
    let block: NextBlock = { obj, mask, exp, mode, deq in
      let calledAt = Date()
      let prevIn = Thread.isMainThread ? inPublicNext : false
      let prevFired = Thread.isMainThread ? privateFiredInPublic : false
      if Thread.isMainThread { (inPublicNext, privateFiredInPublic) = (true, false) }
      let event = unsafeBitCast(orig, to: NextFn.self)(obj, pubSel, mask, exp, mode, deq)
      let firedPriv = Thread.isMainThread ? privateFiredInPublic : false
      if Thread.isMainThread { (inPublicNext, privateFiredInPublic) = (prevIn, prevFired) }
      if !hasPriv || !firedPriv {
        emitNext {
          NextCall(
            via: hasPriv ? "pub-direct" : "pub-only", mask: mask, expiration: exp as Date?,
            calledAt: calledAt, mode: mode as String?, dequeue: deq, returned: event,
            stack: Array(Thread.callStackSymbols.prefix(15)))
        }
      }
      return event
    }
    let imp = imp_implementationWithBlock(block)
    pubNextSwizzle = Swizzle(
      method: pubMethod, original: method_setImplementation(pubMethod, imp), installed: imp)
  }

  private static func emitNext(_ build: () -> NextCall) {
    guard Thread.isMainThread, isTracing, !isInsideHook else { return }
    isInsideHook = true
    defer { isInsideHook = false }
    onNext?(build())
  }

  private static func installDiscard() {
    let sel = #selector(NSApplication.discardEvents(matching:before:))
    guard let method = class_getInstanceMethod(NSApplication.self, sel) else { return }
    let orig = method_getImplementation(method)
    let block: @convention(block) (AnyObject, UInt64, NSEvent?) -> Void = { obj, mask, before in
      if Thread.isMainThread, isTracing, !isInsideHook {
        isInsideHook = true
        onDiscard?(mask, before, Array(Thread.callStackSymbols.prefix(15)))
        isInsideHook = false
      }
      unsafeBitCast(orig, to: DiscardFn.self)(obj, sel, mask, before)
    }
    let imp = imp_implementationWithBlock(block)
    discardSwizzle = Swizzle(
      method: method, original: method_setImplementation(method, imp), installed: imp)
  }

  private static func installPost() {
    let sel = #selector(NSApplication.postEvent(_:atStart:))
    guard let method = class_getInstanceMethod(NSApplication.self, sel) else { return }
    let orig = method_getImplementation(method)
    let block: @convention(block) (AnyObject, NSEvent, Bool) -> Void = { obj, event, atStart in
      unsafeBitCast(orig, to: PostFn.self)(obj, sel, event, atStart)
      guard Thread.isMainThread, isTracing, !isInsideHook else { return }
      isInsideHook = true
      onPost?(event, atStart)
      isInsideHook = false
    }
    let imp = imp_implementationWithBlock(block)
    postSwizzle = Swizzle(
      method: method, original: method_setImplementation(method, imp), installed: imp)
  }
}
