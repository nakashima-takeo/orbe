#if DEBUG
  import AppKit
  import OrbeEditorCore
  import OrbeTerminalCore
  import OrbeTerminalWire
  import SwiftUI

  enum EditorShellFixtures {
    private static let copied = [
      "README.md", "Package.swift",
      "Sources/Orbe/Features/Editor/EditorSession.swift",
      "Sources/Orbe/Features/Editor/FileIcons.swift",
      "Sources/Orbe/Features/Editor/FileTree.swift",
      "docs/spec/editor/diff.md", "docs/spec/editor/code.md", "app/file-icons/theme.json",
    ]

    @MainActor final class Scene {
      private let tab: WorkspaceTab
      let faces: GroupFaces
      let directory: URL
      var pane: EditorPaneView { faces.view.editor }
      private var warmWindow: NSWindow?

      init(tab: WorkspaceTab, faces: GroupFaces, directory: URL) {
        self.tab = tab
        self.faces = faces
        self.directory = directory
      }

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
        pane.tree.status?.badge(of: "README.md") == .modified
          && pane.tree.status?.badge(of: "docs/spec/editor/shell.md") == .added
          && faces.editor.documents.allSatisfy { $0.waitUntilCaughtUp(timeout: 0) }
      }

      func openMoreFiles() throws {
        let session = faces.editor
        try session.open(directory.appendingPathComponent("docs/spec/editor/shell.md"), as: .pinned)
        let notes = try session.open(directory.appendingPathComponent("notes.txt"), as: .pinned)
        session.documentStack(of: notes).responder.perform(
          Selector(("insertText:")), with: "- ")
        try "# outside\n".write(
          to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        for name in ["theme.json", "FileTree.swift"] {
          if let document = session.documents.first(where: { $0.url.lastPathComponent == name }) {
            session.activate(document.url)
          }
        }
      }

      var isOpenFilesReady: Bool {
        let session = faces.editor
        let badges = session.documents.map { session.badge(of: $0) }
        return session.documents.count == 5
          && session.documents.contains { $0.isDiskChanged }
          && badges.contains(.added) && badges.contains(.untracked) && badges.contains(.modified)
      }

      func search(_ query: SearchQuery) {
        pane.filesPanel = .search
        pane.projectSearch.restore(query)
        pane.projectSearch.search()
      }

      var isSearchDone: Bool { !pane.projectSearch.isSearching }

      var view: some View { ShellPane(pane: pane) }
    }

    @MainActor static func scene(queriesRoot: URL, in place: URL) throws -> Scene {
      let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
      let dir = place.appendingPathComponent("orbe-editor-shell-\(UUID().uuidString)")
      for relative in copied {
        let dest = dir.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
          at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent(relative), to: dest)
      }
      let git = FixtureGit(directory: dir)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "gallery@orbe.dev"])
      try git(["config", "user.name", "gallery"])
      try git(["add", "-A"])
      try git(["commit", "-qm", "gallery"])
      let readme = dir.appendingPathComponent("README.md")
      try (try String(contentsOf: readme, encoding: .utf8) + "\n<!-- gallery -->\n")
        .write(to: readme, atomically: true, encoding: .utf8)
      try "# 面の骨\n".write(
        to: dir.appendingPathComponent("docs/spec/editor/shell.md"), atomically: true,
        encoding: .utf8)
      try git(["add", "docs/spec/editor/shell.md"])
      try "todo\n".write(
        to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

      let faces = GroupFaces(
        group: TabGroup(key: GitWorktreeRoot.root(of: dir.path)),
        editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      let tab = faces.showFixtureTab(cwd: dir.path)
      faces.editor.selectScreen(.files)
      let readmeDocument = try faces.editor.open(readme, as: .pinned)
      faces.editor.documentStack(of: readmeDocument).responder.perform(
        Selector(("insertText:")), with: "# ")
      _ = try faces.editor.open(
        dir.appendingPathComponent("app/file-icons/theme.json"), as: .preview)
      _ = try faces.editor.open(
        dir.appendingPathComponent("Sources/Orbe/Features/Editor/FileTree.swift"), as: .pinned)
      return Scene(tab: tab, faces: faces, directory: dir)
    }

    private struct ShellPane: NSViewRepresentable {
      let pane: EditorPaneView

      func makeNSView(context: Context) -> EditorPaneView { pane }

      func updateNSView(_ view: EditorPaneView, context: Context) {}
    }
  }
  extension EditorShellFixtures {
    @MainActor static func barParts() -> some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          branchChip
          pullRequestChip
          branchChip.frame(width: 120)
        }
        HStack(spacing: 8) {
          syncButton(upstream: .init(name: "origin/feat", divergence: .init(ahead: 2, behind: 1)))
          syncButton(
            upstream: .init(name: "origin/feat", divergence: .init(ahead: 2, behind: 1)),
            isNetworking: true)
          syncButton(upstream: .init(name: "origin/feat", divergence: nil))
          syncButton(upstream: nil)
        }
        HStack(spacing: 8) {
          EditorBarIconButton(glyph: EditorGlyphs.sidebarToggle, help: "ツリーを開く") {}
          EditorBarIconButton(
            glyph: EditorGlyphs.sidebarToggle, isPressed: true, help: "ツリーを閉じる"
          ) {}
          EditorBarIconButton(glyph: EditorGlyphs.refresh, help: "再読込") {}
          EditorBarIconButton(glyph: EditorGlyphs.openFile, help: "GitHub で開く") {}
        }
        HStack(spacing: 8) {
          commitButton(isOpen: false)
          commitButton(isOpen: true)
          ScmCommitButton(counts: nil, isOpen: false, toggle: {})
        }
        HStack(spacing: 8) {
          reviewButton(isOpen: false)
          reviewButton(isOpen: true)
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    @MainActor static func bars(_ screen: EditorScreen, widths: [CGFloat]) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(widths, id: \.self) { width in
          bar(screen).frame(width: width)
        }
      }
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    @MainActor static func filesFindBars() -> some View {
      VStack(alignment: .leading, spacing: 8) {
        bar(.files, field: findModel("isEditorOpen", selected: 2, total: 3))
        bar(
          .files, file: previewFile, field: findModel("isEditorOpen", selected: nil, total: 3))
        bar(.files, field: findModel("isEditorOpne", selected: nil, total: 0))
        bar(.files, field: findModel("isEditorOpen", selected: 2, total: 3, focused: false))
        bar(.files, field: findModel("", selected: nil, total: nil))
      }
      .frame(width: 1100)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    @MainActor static func filesActionBars() -> some View {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(actionFiles.enumerated()), id: \.offset) { _, file in
          bar(.files, file: file).frame(width: 1100)
        }
        ForEach(Array(actionFiles.enumerated()), id: \.offset) { _, file in
          bar(.files, file: file).frame(width: 640)
        }
      }
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    @MainActor private static func findModel(
      _ needle: String, selected: Int?, total: Int?, focused: Bool = true
    ) -> SearchBarModel {
      let model = SearchBarModel()
      model.showsUnknownPosition = true
      model.needle = needle
      model.focused = focused
      model.updateCount(selected: selected, total: total)
      return model
    }

    @MainActor static func bar(
      _ screen: EditorScreen, file: EditorShellModel.CurrentFile = currentFile,
      field: SearchBarModel? = nil
    ) -> some View {
      EditorBarRow {
        EditorSidebarToggle(isOpen: true) {}
        EditorScreenSwitch(
          selection: screen, changesCount: 6, pullRequestNumber: 214, select: { _ in }
        )
        .fixedSize()
        switch screen {
        case .changes:
          HStack(spacing: EditorBarRoot.spacing) {
            EditorBarSeparator()
            branchChip
          }
          .editorBarPart(drops: .chip, grows: .chipWide)
          syncButton(upstream: .init(name: "origin/feat", divergence: .init(ahead: 2, behind: 1)))
        case .pullRequest:
          HStack(spacing: EditorBarRoot.spacing) {
            EditorBarSeparator()
            pullRequestChip
          }
          .editorBarPart(drops: .chip, grows: .chipWide)
          EditorBarIconButton(glyph: EditorGlyphs.refresh, help: "再読込") {}
          EditorBarIconButton(glyph: EditorGlyphs.openFile, help: "GitHub で開く") {}
        case .files:
          HStack(spacing: EditorBarRoot.spacing) {
            EditorBarSeparator()
            EditorItemButton(
              isOpen: false, help: "開いているファイルの一覧", action: {},
              label: { EditorCurrentFileLabel(file: file) })
          }
          .editorBarPart(grows: .itemWide)
          if file.isPreview {
            EditorTag(text: "プレビュー").editorBarPart(drops: .chip)
            EditorTextButton(title: "開いたままにする", style: .filled) {}
          }
          EditorBarFindField(model: field ?? findModel("isEditorOpen", selected: 2, total: 3))
        }
        EditorPeekHint(isPeeking: false).editorBarPart(.trailing, drops: .hint)
        switch screen {
        case .changes: commitButton(isOpen: false)
        case .pullRequest: reviewButton(isOpen: false)
        case .files:
          if let action = file.action { EditorFileActionButton(action: action) {} }
        }
      }
    }

    private static let currentFile = EditorShellModel.CurrentFile(
      directory: "App/Layout/", name: "AppShell.swift", isPreview: false, mark: .unsaved,
      showsKeepOpenKey: false)

    private static let actionFiles = [
      actionFile("guide.md", .show(.code)), actionFile("logo.svg", .show(.rendered)),
      actionFile("index.html", .openInBrowser(saves: false)),
      actionFile("index.html", .openInBrowser(saves: true)),
    ]

    private static func actionFile(
      _ name: String, _ action: EditorShellModel.FileAction
    ) -> EditorShellModel.CurrentFile {
      EditorShellModel.CurrentFile(
        directory: "docs/", name: name, isPreview: false,
        mark: action == .openInBrowser(saves: true) ? .unsaved : .none, action: action,
        showsKeepOpenKey: false)
    }

    private static let previewFile = EditorShellModel.CurrentFile(
      directory: "App/Layout/", name: "AppShell.swift", isPreview: true, mark: .none,
      showsKeepOpenKey: false)

    @MainActor private static var branchChip: some View {
      ScmBranchChip(label: "feat/editor-overlay")
    }

    @MainActor private static func syncButton(
      upstream: GitStatus.Upstream?, isNetworking: Bool = false
    ) -> some View {
      let branch = GitStatus.Branch(name: "feat/editor-overlay", commit: "0", upstream: upstream)
      return ScmSyncState(branch: branch, isNetworking: isNetworking).map {
        ScmSyncButton(state: $0, sync: {}, publish: {})
      }
    }

    @MainActor private static var pullRequestChip: some View {
      EditorBarChip(
        help: "プルリクエストを選ぶ", action: {},
        content: {
          Text("#214").foregroundStyle(Color.theme.editorMuted)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Layout.editorBarChipGap) {
              Text("feat/editor-overlay")
              EditorGlyphView(
                glyph: EditorGlyphs.arrowRight, size: 12, color: Color.theme.editorMuted)
              Text("main").foregroundStyle(Color.theme.editorMuted)
            }
            .fixedSize()
            EditorReadableName(
              "feat/editor-overlay", prefixLength: Theme.Layout.editorBarChipReadablePrefix,
              truncation: .tail
            ) { Text($0) }
          }
          EditorGlyphView(
            glyph: EditorGlyphs.chevronDown, size: 12, color: Color.theme.editorMuted)
        })
    }

    @MainActor private static func commitButton(isOpen: Bool) -> some View {
      ScmCommitButton(counts: GitLineCounts(added: 125, deleted: 3), isOpen: isOpen, toggle: {})
    }

    @MainActor private static func reviewButton(isOpen: Bool) -> some View {
      EditorBarActionButton(
        title: "レビュー", isOpen: isOpen, help: "レビュー、未送信のコメント 1", action: {},
        badge: {
          HStack(spacing: 3) {
            EditorGlyphView(
              glyph: EditorGlyphs.comment, size: 12, color: Color.theme.editorWaiting)
            Text("1").font(Font.theme.editorBarCount).foregroundStyle(Color.theme.editorWaiting)
          }
        })
    }
  }

  private final class FixtureTerminal: TabTerminal {
    var onEvent: ((TerminalEvent) -> Void)?
    var onStatusChange: (() -> Void)?
    let status = TerminalStatus.available
    var isAwaitingStart = false
    let acceptsInput = false
    let hasRunningShell = false
    let isCatchingUp = false
    let isAtPrompt = false
    let passesInput = false

    func start(_ launch: TerminalLaunch) {}
    func reconnect(to terminal: RunningTerminal) {}
    func keep(_ value: Data) {}
    func paste(_ text: String) {}
    func press(_ key: TerminalKeyPress) {}
    func discardHeldInputs() {}
    func readText(scrollback: Bool, completion: @escaping (String?) -> Void) { completion("") }
    func makeSurface(in view: SurfaceView) -> GhosttySurface? { nil }
    func recover() {}
    func close() {}
  }

  extension GroupFaces {
    @MainActor static func fixtureWithoutAutoFetch(root: String, queriesRoot: URL) -> GroupFaces {
      let faces = GroupFaces(
        group: TabGroup(key: root),
        editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      var settings = SettingsLayer()
      settings[SettingKeys.scmAutoFetch] = false
      faces.view.editor.settings = { EffectiveSettings(settings) }
      return faces
    }

    @MainActor func showFixtureTab(cwd: String) -> WorkspaceTab {
      let tab = WorkspaceTab(id: 1, cwd: cwd, group: group, terminal: FixtureTerminal())
      tab.recordMaterializationStarted()
      let face = GroupFacesView.TabFace.terminal(
        SurfaceScrollView(
          surfaceView: SurfaceView(frame: .zero, terminal: tab.terminalBody!.terminal)))
      view.add(face: face)
      view.show(face: face)
      return tab
    }
  }
#endif
