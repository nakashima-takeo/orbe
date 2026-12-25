#if DEBUG
  import AppKit
  import SwiftUI

  enum ScmFixtures {
    static let branch = "feature/agent-hooks"

    @MainActor final class Scene {
      private let tab: WorkspaceTab
      let directory: URL
      let origin: URL?
      var group: TabGroup { tab.group }
      var pane: EditorPaneView { group.view.editor }
      var panel: ScmPanel { pane.scm }
      private var warmWindow: NSWindow?

      init(tab: WorkspaceTab, directory: URL, origin: URL?) {
        self.tab = tab
        self.directory = directory
        self.origin = origin
      }

      var git: FixtureGit { FixtureGit(directory: directory) }

      func cleanup() {
        warmWindow = nil
        pane.removeFromSuperview()
      }

      func warmUp(size: NSSize = NSSize(width: 1100, height: 640)) {
        let window = NSWindow(
          contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.contentView = pane
        pane.layoutSubtreeIfNeeded()
        warmWindow = window
      }

      var isReady: Bool {
        panel.changes.staged.count == 1 && panel.changes.changes.count == 3
          && panel.graph?.commits.count == 5 && panel.isHeadPushed == false
          && panel.layout.items.count == 7 && panel.commitTree.commits.count == 5
      }

      var isSectionsReady: Bool {
        panel.changes.staged.count == 3 && panel.changes.changes.count == 3
      }

      var view: some View { ScmPane(pane: pane) }
    }

    @MainActor static func cards() -> some View {
      let failure = SourceControl.Failure(kind: .sync, cause: .git(.authentication))
      return EditorDockStack {
        EmptyView()
      } cards: {
        ScmRunningCard(
          kind: .sync, progress: "Writing objects: 62% (31/50), 18.42 KiB | 2.10 MiB/s", stop: {})
        ScmRunningCard(kind: .commit, progress: nil, stop: {})
        EditorFailureCard(text: ScmFailureText.card(failure, .ja) ?? "", dismiss: {})
      }
      .frame(width: Theme.Layout.editorDockWidth, height: 200)
      .padding(EditorDockRoot.margin)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      .background(Color.theme.bgBase)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    @MainActor static func discardConfirmation(many: Bool) -> some View {
      let file = { (path: String, trash: Bool) in
        ScmChanges.File(
          row: GitStatus.Row(path: path, originalPath: nil), badge: trash ? .untracked : .modified,
          opensAsFile: true, discardMovesToTrash: trash)
      }
      let files =
        many
        ? [
          file("src/agent/StateHooks.swift", false), file("README.md", false),
          file("src/agent/EmitBuffer.swift", true),
        ]
        : [file("src/agent/StateHooks.swift", false)]
      let confirm = EditorConfirm()
      confirm.show(ScmDiscardGate.confirmation(files, language: .ja)) {}
      return EditorConfirmRoot(
        confirm: confirm, localization: LocalizationStore(language: .ja),
        translucency: ChromeTranslucency()
      )
      .background(Color.theme.bgBase)
    }

    @MainActor static func scene(queriesRoot: URL, in place: URL) throws -> Scene {
      let base = place.appendingPathComponent("orbe-scm-\(UUID().uuidString)", isDirectory: true)
      let dir = base.appendingPathComponent("repo", isDirectory: true)
      let origin = base.appendingPathComponent("origin.git", isDirectory: true)
      try makeRepository(dir, origin: origin)
      return changesScene(dir, origin: origin, queriesRoot: queriesRoot)
    }

    @MainActor static func sectionsScene(queriesRoot: URL, in place: URL) throws -> Scene {
      let dir = place.appendingPathComponent(
        "orbe-scm-sections-\(UUID().uuidString)", isDirectory: true)
      try makeSectionsRepository(dir)
      return changesScene(dir, origin: nil, queriesRoot: queriesRoot)
    }

    @MainActor static func changesScene(
      _ dir: URL, origin: URL?, queriesRoot: URL
    ) -> Scene {
      let group = TabGroup(
        key: GitWorktreeRoot.root(of: dir.path),
        editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      var settings = SettingsLayer()
      settings[SettingKeys.scmAutoFetch] = false
      group.view.editor.settings = { EffectiveSettings(settings) }
      let tab = WorkspaceTab(id: 1, cwd: dir.path, group: group)
      group.view.add(face: tab.tabFace)
      group.view.show(face: tab.tabFace)
      group.editor.selectScreen(.changes)
      return Scene(tab: tab, directory: dir, origin: origin)
    }

    private static func makeSectionsRepository(_ dir: URL) throws {
      let write = { (path: String, text: String) in
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
      }
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let git = FixtureGit(directory: dir)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "gallery@orbe.dev"])
      try git(["config", "user.name", "gallery"])
      let shell = "Sources/Orbe/App/Layout/AppShell.swift"
      let stream = "Sources/Orbe/Features/Editor/ChangesStream.swift"
      let shellText = { (stage: String) in
        "struct AppShell: View {\n  var body: some View {\n    ChromeTopBar(model: model.chrome)\n"
          + "    ChromeTabStrip(model: model.tabs)\n    \(stage)\n  }\n}\n"
      }
      let streamText = { (selection: String, extra: String) in
        "struct ChangesStream: View {\n  @Bindable var session: EditorSession\n"
          + "  @State private var selection\(selection)\n  @Environment(\\.git) private var git\n\n"
          + "  func stage(_ hunk: DiffHunk) async {\n    await git.stageFile(hunk.path)\n\(extra)  }\n}\n"
      }
      try write(shell, shellText("GroupFacesContainer(group: activeGroup)"))
      try write(stream, streamText(": DiffHunk?", ""))
      try write("docs/spec/editor/faces.md", "# 面\n\n端末の上に重なるエディターの面。\n")
      try write("README.md", "# orbe\n\n端末とエディターを 1 つの窓で扱う。\n")
      try git(["add", "-A"])
      try git(["commit", "-qm", "editor: 面の土台"])
      try write(
        shell, shellText("TerminalStage(tab: activeTab)\n      .overlay { EditorOverlay() }"))
      try write(
        "Sources/Orbe/Features/Editor/EditorOverlay.swift",
        "import SwiftUI\n\n/// 端末の上に重なるエディターの面。\nstruct EditorOverlay: View {\n"
          + "  var body: some View { EditorBar() }\n}\n")
      try write(stream, streamText(" = LineSelection()", ""))
      try git(["add", "-A"])
      try write(stream, streamText(" = LineSelection()", "    await reloadStatus()\n"))
      try write(
        "Sources/Orbe/Features/Editor/EditorBar.swift",
        "import SwiftUI\n\n/// エディターの上端のバー。\nstruct EditorBar: View {\n"
          + "  var body: some View { HStack(spacing: 6) {} }\n}\n")
      try FileManager.default.removeItem(
        at: dir.appendingPathComponent("docs/spec/editor/faces.md"))
    }

    @MainActor static func unmanagedScene(queriesRoot: URL, in place: URL) throws -> Scene {
      let dir = place.appendingPathComponent(
        "orbe-scm-plain-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Data("# notes\n".utf8).write(to: dir.appendingPathComponent("README.md"))
      let group = TabGroup(
        key: dir.path, editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      let tab = WorkspaceTab(id: 1, cwd: dir.path, group: group)
      group.view.add(face: tab.tabFace)
      group.view.show(face: tab.tabFace)
      group.editor.selectScreen(.changes)
      return Scene(tab: tab, directory: dir, origin: nil)
    }

    private static func makeRepository(_ dir: URL, origin: URL) throws {
      let write = { (path: String, text: String) in
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
      }
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let git = FixtureGit(directory: dir)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "gallery@orbe.dev"])
      try git(["config", "user.name", "gallery"])
      try git(["init", "-q", "--bare", "-b", "main", origin.path])
      try git(["remote", "add", "origin", origin.path])
      let commit = { (subject: String, files: [(String, String)]) in
        for (path, text) in files { try write(path, text) }
        try git(["add", "-A"])
        try git(["commit", "-qm", subject])
      }
      let registry = "final class HookRegistry {\n  var hooks: [String] = []\n"
      let pool = "final class FramePool {\n  var frames: [Int] = []\n"
      try commit(
        "renderer: frame pool を導入",
        [
          ("README.md", "# agent hooks\n\nエージェントの状態の知らせを描画へ渡す。\n"),
          ("src/renderer/FramePool.swift", "final class FramePool {}\n"),
          ("src/agent/StateHooks.swift", EditorDiffFixtures.original),
          ("src/agent/HookRegistry.swift", registry + "}\n"),
        ])
      try commit(
        "Merge pull request #128 from orbe/renderer-pool",
        [("src/renderer/FramePool.swift", pool + "}\n")])
      try git(["push", "-q", "-u", "origin", "main"])
      try git(["switch", "-q", "-c", branch, "--track", "origin/main"])
      try commit(
        "wip: HookRegistry の登録順を整理",
        [("src/agent/HookRegistry.swift", registry + "  var order: [Int] = []\n}\n")])
      try commit(
        "EmitBuffer: tail merge を追加",
        [("src/renderer/FramePool.swift", pool + "  var tail: Int?\n}\n")])
      try commit(
        "StateHooks: emit(coalesce:) を実装",
        [("src/agent/StateHooks.swift", EditorDiffFixtures.original + "\n// coalesce\n")])
      try write("src/agent/EmitBuffer.swift", "final class EmitBuffer {\n  var tail: Int?\n}\n")
      try git(["add", "src/agent/EmitBuffer.swift"])
      try write("src/agent/StateHooks.swift", EditorDiffFixtures.edited + "\n// coalesce\n")
      try write("src/agent/HookRegistry.swift", registry + "  var order: [Int] = [1, 2]\n}\n")
      try write("README.md", "# agent hooks\n\nエージェントの状態の知らせを、畳んでから描画へ渡す。\n")
    }

    private struct ScmPane: NSViewRepresentable {
      let pane: EditorPaneView

      func makeNSView(context: Context) -> EditorPaneView { pane }

      func updateNSView(_ view: EditorPaneView, context: Context) {}
    }
  }
#endif
