import Foundation

enum HarnessTabUnavailableReason: Equatable {
  case databaseUnavailable(String)
  case corruptConversation
  case loadFailed(String)
}

enum HarnessTabBinding {
  case dormant
  case saved(HarnessSavedConversation, resumeError: String? = nil)
  case fresh
  case live(HarnessHub)
  case failed(String)
  case unavailable(HarnessTabUnavailableReason)
}

/// ハーネスタブ固有の所有物（会話 ID・同期 cwd・ホストビュー・結合状態・ハブ購読）。
final class HarnessTabBody {
  typealias Rebind = @MainActor (HarnessTabBody) -> Void

  let conversationId: UUID
  private(set) var cwd: String
  let hostView: HarnessTabHostView
  var binding: HarnessTabBinding
  private(set) var conversationTitle: String?
  private(set) var knownWorkspaceId: UUID?
  private(set) var isClosed = false

  private var rebind: Rebind?
  private weak var observedHub: HarnessHub?
  private var observerId: UUID?
  var resumeTask: Task<Void, Never>?

  var onTitleChange: (() -> Void)?
  var onCwdSync: (() -> Void)?

  init(
    conversationId: UUID,
    cwd: String,
    hostView: HarnessTabHostView,
    binding: HarnessTabBinding,
    conversationTitle: String? = nil,
    rebind: Rebind? = nil
  ) {
    self.conversationId = conversationId
    self.cwd = cwd
    self.hostView = hostView
    self.binding = binding
    self.conversationTitle = Self.normalizeTitle(conversationTitle)
    switch binding {
    case .saved(let saved, _):
      self.knownWorkspaceId = saved.workspaceId
    case .live(let hub):
      self.knownWorkspaceId = hub.workspaceId
    case .dormant, .fresh, .failed, .unavailable:
      self.knownWorkspaceId = nil
    }
    self.rebind = rebind
  }

  deinit {
    MainActor.assumeIsolated { detachForClose() }
  }

  /// 既知タイトルのみを返す（未選択・読込失敗閉鎖で cwd 派生名が DB 本来の `title` を潰さない）。
  func closureTitle(explicitTitle: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(explicitTitle)
      ?? HarnessTextSanitizer.sanitizeOptionalTitle(conversationTitle)
  }

  /// DB 上の `workspace_id` が閉鎖元と一致確認済みかつ非空のときのみ `rootPath` を返す。
  func closureWorkspaceRootPath(workspaceId: UUID, rootPath: String) -> String? {
    guard knownWorkspaceId == workspaceId, !rootPath.isEmpty else { return nil }
    return rootPath
  }

  func materialize() {
    guard case .dormant = binding, let action = rebind else { return }
    rebind = nil
    MainActor.assumeIsolated { action(self) }
  }

  @MainActor
  func applySavedConversation(_ saved: HarnessSavedConversation, resumeError: String? = nil) {
    guard !isClosed else { return }
    knownWorkspaceId = saved.workspaceId
    binding = .saved(saved, resumeError: resumeError)
    syncConversationTitle(saved.title)
    if saved.cwd != cwd {
      cwd = saved.cwd
      onCwdSync?()
    }
  }

  @MainActor
  func attachHub(_ hub: HarnessHub) {
    guard !isClosed, hub.conversationId == conversationId.uuidString else { return }
    removeCurrentObserver()
    knownWorkspaceId = hub.workspaceId
    binding = .live(hub)
    syncConversationTitle(hub.title)
    observedHub = hub
    observerId = hub.addObserver { [weak self] event in
      MainActor.assumeIsolated {
        self?.handleHubEvent(event)
      }
    }
  }

  @MainActor
  func syncConversationTitle(_ raw: String?) {
    let normalized = Self.normalizeTitle(raw)
    guard normalized != conversationTitle else { return }
    conversationTitle = normalized
    onTitleChange?()
  }

  /// 終了確定時の再開接続キャンセル。`isClosed` は立てない。
  @MainActor
  func cancelResumeTask() {
    resumeTask?.cancel()
    resumeTask = nil
  }

  @MainActor
  func detachForClose() {
    isClosed = true
    cancelResumeTask()
    removeCurrentObserver()
  }

  @MainActor
  private func handleHubEvent(_ event: HarnessHubEvent) {
    switch event {
    case .titleChanged(let next):
      syncConversationTitle(next)
    case .fatal(let reason):
      removeCurrentObserver()
      binding = .failed(reason)
    case .entriesAppended, .pendingChanged, .sessionsChanged, .inquiriesChanged,
      .unreadCompletionChanged:
      break
    }
  }

  @MainActor
  private func removeCurrentObserver() {
    if let id = observerId {
      observedHub?.removeObserver(id)
    }
    observerId = nil
    observedHub = nil
  }

  private static func normalizeTitle(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty else { return nil }
    return raw
  }
}
