import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension WindowControllerHarnessSettingsTests {
  private func readAXValue(from object: NSObject, forKey key: String) -> Any? {
    guard object.responds(to: NSSelectorFromString(key)) else { return nil }
    return object.value(forKey: key)
  }

  private func findGearButtonLabel(in window: NSWindow) throws -> String? {
    let selector = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
    let previous =
      NSApp.responds(to: selector)
      ? ((NSApp.value(forKey: "accessibilityEnhancedUserInterface") as? Bool) ?? false) : false
    if NSApp.responds(to: selector) {
      NSApp.setValue(true, forKey: "accessibilityEnhancedUserInterface")
    }
    defer {
      if NSApp.responds(to: selector) {
        NSApp.setValue(previous, forKey: "accessibilityEnhancedUserInterface")
      }
    }
    flush(window)
    let root = try XCTUnwrap(window.contentView)
    var queue: [NSObject] = [root]
    var visited: Set<ObjectIdentifier> = []
    while !queue.isEmpty {
      let current = queue.removeFirst()
      guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
      let rawRole = readAXValue(from: current, forKey: "accessibilityRole")
      let role =
        (rawRole as? NSAccessibility.Role)
        ?? (rawRole as? String).map(NSAccessibility.Role.init)
      let label = readAXValue(from: current, forKey: "accessibilityLabel") as? String
      if role == .button, let label, label.contains("⌘,") {
        return label
      }
      if let children = readAXValue(from: current, forKey: "accessibilityChildren") as? [Any] {
        for child in children {
          if let obj = child as? NSObject { queue.append(obj) }
        }
      }
      if let view = current as? NSView {
        for subview in view.subviews { queue.append(subview) }
      }
    }
    return nil
  }

  func testCLISettingIsAskedForInTheWorkspaceFolderWhenTheFolderOfTheTabIsUnknown() throws {
    let repo = try TempGitRepo(name: "wc-effort-folder")
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: "")])
        ])
    ).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let wc = WindowController(window: OrbeWindowFake(), terminals: TabTerminalsFake())
    defer { wc.session.finalizeHarnessForTermination() }
    XCTAssertEqual(wc.activeTab?.cwd, "", "前提: タブのフォルダーが分からない")
    let model = "claude-opus-4-6"
    wc.harnessHubRegistry.commitModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: model,
        options: [HarnessACPSelectOption(value: model, name: model)]),
      origin: .acp, source: wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.current.id))
    wc.harnessRuntime.effortCatalog.recordFetched(
      [
        model: HarnessEffortCandidates(
          options: HarnessEffortScene.claudeEfforts, recommended: nil)
      ], for: .claude, startedAt: .now)
    var folders: [String] = []
    wc.harnessRuntime.modelProbeStore.canLaunchCLI = {
      folders.append($0)
      return false
    }

    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    palette.openSubpalette(.harnessFallback)
    let render = palette.render
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label.hasPrefix("候補を追加") })
    render.onActivate()
    render.selected = try XCTUnwrap(render.rows.firstIndex { $0.label == "opus-4-6" })
    XCTAssertTrue(render.onRight())

    pumpMain(until: { !folders.isEmpty }, "CLI の設定の値の問い合わせ")
    XCTAssertEqual(folders, [repo.root])
  }

  func testShowSettingsPaletteKeepsFixedGearTooltipAndWiresModelCache() throws {
    let repo = try TempGitRepo(name: "wc-gear-model-cache")
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
        ])
    ).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }

    wc.harnessHubRegistry.commitModelCache(
      kind: .claude,
      choice: HarnessModelChoice(
        configId: "model", currentValue: "claude-opus-4-6",
        options: [HarnessACPSelectOption(value: "claude-opus-4-6", name: "Claude Opus 4.6")]),
      origin: .acp, source: wc.harnessRuntime.probeSource(for: .claude, workspaceId: wc.current.id))

    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)

    let l10n = LocalizationStore(language: .ja)
    let statusView = StatusRowView(model: wc.model.statusModel)
      .frame(width: 600, height: Chrome.barHeight)
      .environment(\.localization, l10n)
    let statusWindow = OrbeWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 600, height: 60)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    statusWindow.contentView = NSHostingView(rootView: statusView)
    holdUntilTestEnds(statusWindow)
    XCTAssertEqual(
      try findGearButtonLabel(in: statusWindow), "設定 (⌘,)",
      "TopBar 歯車ツールチップは固定文言のまま不変")

    palette.openSubpalette(.harnessFallback)
    palette.render.selected = try XCTUnwrap(
      palette.render.rows.firstIndex { $0.label.hasPrefix("候補を追加") })
    palette.render.onActivate()
    XCTAssertEqual(
      palette.render.placeholder, L10n.string(.settingsHarnessFallbackPickerPlaceholder, .ja),
      "前提: 共通ピッカーが開いた")
    XCTAssertTrue(
      palette.render.rows.contains { $0.label == "opus-4-6" && $0.enabled },
      "hubRegistry キャッシュ候補が共通ピッカーへ配線される")
  }
}
