import AppKit
import GhosttyKit

extension Ghostty {
  func handleAction(_ app: ghostty_app_t?, _ target: ghostty_target_s, _ action: ghostty_action_s)
    -> Bool
  {
    switch action.tag {
    case GHOSTTY_ACTION_RENDER:
      let surf: ghostty_surface_t? = surface(of: target)
      guard let surf else { return false }
      drawSurface(surf)
      return true

    case GHOSTTY_ACTION_SET_TITLE, GHOSTTY_ACTION_SET_TAB_TITLE:
      guard let surf = surface(of: target), let cstr = action.action.set_title.title,
        action.tag == GHOSTTY_ACTION_SET_TAB_TITLE || isHandlingInput(surf)
      else { return true }
      let event = TerminalEvent.title(String(cString: cstr))
      DispatchQueue.main.async { [weak self] in self?.surface(for: surf)?.onEvent?(event) }
      return true

    // 出力によるタイトルと作業フォルダーは、同じ出力を読んだ端末ホストが伝える。
    case GHOSTTY_ACTION_PWD: return true

    case GHOSTTY_ACTION_RING_BELL:
      DispatchQueue.main.async { SystemBeep.ring() }
      return true

    // タブを閉じる終了では、この呼び出しから戻った後、同じ処理の中で close_surface_cb が呼ばれる。
    case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
      guard let surf = surface(of: target) else { return false }
      DispatchQueue.main.async { [weak self] in
        guard let surface = self?.surface(for: surf), !surface.hasRequestedClose else { return }
        surface.onEvent?(.exitedStayingOpen)
      }
      return false

    case GHOSTTY_ACTION_RELOAD_CONFIG:
      guard action.action.reload_config.soft else {
        reloadConfig()
        return true
      }
      if let surf = surface(of: target) {
        updateConfig(of: surf)
      } else if let app {
        ghostty_app_update_config(app, config)
        restoreViewOnlyConfig()
      }
      return true

    case GHOSTTY_ACTION_CONFIG_CHANGE:
      if target.tag == GHOSTTY_TARGET_APP, let changed = action.action.config_change.config {
        settingsDidChange(changed)
      }
      return true

    case GHOSTTY_ACTION_SEARCH_TOTAL, GHOSTTY_ACTION_SEARCH_SELECTED:
      return handleSearchCount(action, target: target)

    case GHOSTTY_ACTION_CELL_SIZE:
      return handleCellSize(action, target: target)

    case GHOSTTY_ACTION_SCROLLBAR:
      return handleScrollbar(action, target: target)

    case GHOSTTY_ACTION_OPEN_URL:
      return handleOpenURL(action, target: target)

    case GHOSTTY_ACTION_MOUSE_OVER_LINK:
      return handleMouseOverLink(action, target: target)

    case GHOSTTY_ACTION_MOUSE_SHAPE:
      return handleMouseShape(action, target: target)

    default:
      return false
    }
  }

  // キー割り当て set_surface_title によるタイトルは打鍵の処理の中で、出力によるタイトルは ghostty_app_tick の中で届く。
  private func isHandlingInput(_ surface: ghostty_surface_t) -> Bool {
    Thread.isMainThread && self.surface(for: surface)?.isHandlingInput == true
  }

  private func handleSearchCount(_ action: ghostty_action_s, target: ghostty_target_s) -> Bool {
    guard let surf = surface(of: target) else { return true }
    DispatchQueue.main.async { [weak self] in
      guard let v = self?.view(for: surf) else { return }
      if action.tag == GHOSTTY_ACTION_SEARCH_TOTAL {
        let raw = action.action.search_total.total
        v.updateSearchTotal(raw >= 0 ? Int(raw) : nil)
      } else {
        let raw = action.action.search_selected.selected
        v.updateSearchSelected(raw >= 0 ? Int(raw) : nil)
      }
    }
    return true
  }

  private func handleCellSize(_ action: ghostty_action_s, target: ghostty_target_s) -> Bool {
    guard let surf = surface(of: target) else { return true }
    let size = action.action.cell_size
    let cell = CGSize(width: Int(size.width), height: Int(size.height))
    DispatchQueue.main.async { [weak self] in
      guard let surface = self?.surface(for: surf) else { return }
      surface.view.updateCellSize(cell)
      surface.cellSizeDidChange()
    }
    return true
  }

  private func handleScrollbar(_ action: ghostty_action_s, target: ghostty_target_s) -> Bool {
    guard let surf = surface(of: target) else { return true }
    let sb = action.action.scrollbar
    let state = ScrollbarState(total: Int(sb.total), offset: Int(sb.offset), len: Int(sb.len))
    DispatchQueue.main.async { [weak self] in self?.view(for: surf)?.updateScrollbar(state) }
    return true
  }

  private func handleOpenURL(_ action: ghostty_action_s, target: ghostty_target_s) -> Bool {
    let v = action.action.open_url
    let kind = OpenURL.Kind(v.kind)
    let raw: String
    if let ptr = v.url {
      raw = String(data: Data(bytes: ptr, count: Int(v.len)), encoding: .utf8) ?? ""
    } else {
      raw = ""
    }
    guard !raw.isEmpty else { return true }
    if kind == .text || kind == .html {
      DispatchQueue.main.async { OpenURL.open(kind: kind, url: URL(fileURLWithPath: raw)) }
      return true
    }
    let surf = surface(of: target)
    DispatchQueue.main.async { [weak self] in
      let view = surf.flatMap { self?.view(for: $0) }
      let language = view?.localization?.language ?? .systemDefault
      let isDetected = kind == .unknown
      let link = UntrustedLink(
        raw, allowsSchemelessPath: isDetected, opensHTMLInBrowser: isDetected)
      let decision = link.decision
      switch decision {
      case .allow(let target):
        target.open()
      case .confirm(let url):
        UntrustedLinkAlert.confirm(
          url, display: link.displayString(for: decision), origin: .terminal, language: language,
          in: view?.window)
      case .block(let reason):
        UntrustedLinkAlert.block(
          reason, display: link.displayString(for: decision), copy: link.copyString,
          language: language, in: view?.window)
      }
    }
    return true
  }

  private func handleMouseOverLink(_ action: ghostty_action_s, target: ghostty_target_s) -> Bool {
    guard let surf = surface(of: target) else { return true }
    let v = action.action.mouse_over_link
    let url: String?
    if let ptr = v.url, v.len > 0 {
      // swiftlint:disable:next optional_data_string_conversion
      url = String(decoding: UnsafeRawBufferPointer(start: ptr, count: Int(v.len)), as: UTF8.self)
    } else {
      url = nil
    }
    let generation: UInt64? =
      Thread.isMainThread ? MainActor.assumeIsolated { view(for: surf)?.hoverLinkGeneration } : nil
    DispatchQueue.main.async { [weak self] in
      self?.view(for: surf)?.applyHoveredLink(url, generation: generation)
    }
    return true
  }

  private func handleMouseShape(_ action: ghostty_action_s, target: ghostty_target_s) -> Bool {
    guard let surf = surface(of: target) else { return true }
    let shape = action.action.mouse_shape
    let generation: UInt64? =
      Thread.isMainThread ? MainActor.assumeIsolated { view(for: surf)?.hoverLinkGeneration } : nil
    DispatchQueue.main.async { [weak self] in
      self?.view(for: surf)?.applyMouseShape(shape, generation: generation)
    }
    return true
  }

  private func surface(of target: ghostty_target_s) -> ghostty_surface_t? {
    guard target.tag == GHOSTTY_TARGET_SURFACE else { return nil }
    let s: ghostty_surface_t? = target.target.surface
    return s
  }

  private func drawSurface(_ surface: ghostty_surface_t) {
    if Thread.isMainThread {
      ghostty_surface_draw(surface)
    } else {
      DispatchQueue.main.async { ghostty_surface_draw(surface) }
    }
  }
}
