import Foundation

@testable import Orbe

/// ハーネス確認・許可ドック、入力欄、`/` 補完、1 行ステータス行、`model`/`sessions` パレット撮影用 fixture。
@MainActor
extension DesignSceneFixtures {
  private static let permissionOldDiff = """
    return scanUserSkills()
    """

  private static let permissionNewDiff = """
    let repo = scanRepositorySkills(cwd: cwd).filter { trusted.contains($0.digest) }
    return merge(user: scanUserSkills(), repository: repo)
    """

  static func harnessSampleInquiries() -> [HarnessInquiry] {
    [harnessSampleQuestionInquiry(), harnessSamplePermissionInquiry()]
  }

  static func harnessSampleQuestionInquiry() -> HarnessInquiry {
    HarnessInquiry(
      id: "q1",
      sessionId: "s5",
      kind: .question(questions: [
        HarnessUserQuestion(
          question: "リポジトリ内の CLAUDE.md を codex と agy にも補完する方針を選んでください。",
          header: "CLAUDE.md の扱い",
          options: [
            HarnessUserQuestionOption(
              label: "読まない CLI だけ Orbe が補完する",
              description: "推奨 · 3 CLI の前提をそろえる"
            ),
            HarnessUserQuestionOption(
              label: "各 CLI の既定動作に任せる",
              description: "Orbe はローカル指示のみ注入"
            ),
          ],
          multiSelect: false
        ),
        HarnessUserQuestion(
          question: "対象に含める検証項目を選んでください。",
          header: "検証範囲",
          options: [
            HarnessUserQuestionOption(
              label: "単体テストを実行する",
              description: "OrbeTests を直列で実行"
            ),
            HarnessUserQuestionOption(
              label: "スナップショットを更新する",
              description: "gallery と flow の PNG を生成"
            ),
          ],
          multiSelect: true
        ),
      ])
    )
  }

  static func harnessSamplePermissionInquiry() -> HarnessInquiry {
    HarnessInquiry(
      id: "p1",
      sessionId: "s5",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc-perm-1",
          title: "Bash 実行許可",
          kind: "execute",
          options: [
            HarnessACPPermissionOption(
              optionId: "allow_once", name: "今回のみ許可", kind: .allowOnce),
            HarnessACPPermissionOption(
              optionId: "allow_always", name: "常に許可", kind: .allowAlways),
            HarnessACPPermissionOption(
              optionId: "reject_once", name: "拒否", kind: .rejectOnce),
          ],
          content: [
            .diff(
              path: "Sources/Orbe/Features/Harness/HarnessCatalogLoader.swift",
              oldText: permissionOldDiff,
              newText: permissionNewDiff
            ),
            .text("swift test --filter HarnessStreamTests"),
          ],
          contentTruncated: true,
          rawInput: "{\n  \"command\": \"swift test --filter HarnessStreamTests\"\n}",
          rawInputTruncated: false
        )
      )
    )
  }

  static func harnessSampleSlashSkills() -> [HarnessRuntimeSkill] {
    [
      HarnessRuntimeSkill(
        definition: HarnessSkillDefinition(
          name: "plan", directory: "/repo/.orbe/skills/plan", body: "plan body"),
        description: "orbe 向け計画作成（docs/spec 更新と preview 確認を含む）",
        source: .repository,
        overridesUser: true
      ),
      HarnessRuntimeSkill(
        definition: HarnessSkillDefinition(
          name: "visual-check", directory: "/repo/.orbe/skills/visual-check", body: "check body"),
        description: "in-process preview と flow で描画を検証する",
        source: .repository,
        overridesUser: false
      ),
      HarnessRuntimeSkill(
        definition: HarnessSkillDefinition(
          name: "ship", directory: "/Users/demo/orbe/skills/ship", body: "ship body"),
        description: "調査からマージまでを一気通貫で進める",
        source: .user,
        overridesUser: false
      ),
      HarnessRuntimeSkill(
        definition: HarnessSkillDefinition(
          name: "review", directory: "/Users/demo/orbe/skills/review", body: "review body"),
        description: "変更差分を複数観点でレビューし採否案を返す",
        source: .user,
        overridesUser: false
      ),
    ]
  }

  static func harnessInquiryQuestionModel() -> HarnessStreamModel {
    let model = makeLiveStreamModel(inquiries: harnessSampleInquiries(), hasRunningTurn: true)
    model.inquiryDock.selectSingleOption(at: 2, focusOtherIfSelected: false)
    model.inquiryDock.updateOtherText("codex のみ Orbe から補完する", inquiryId: "q1", questionIndex: 0)
    return model
  }

  static func harnessInquiryPermissionModel() -> HarnessStreamModel {
    let model = makeLiveStreamModel(inquiries: harnessSampleInquiries(), hasRunningTurn: true)
    model.inquiryDock.cycleInquiry(delta: 1)
    model.inquiryDock.togglePermissionRawInput()
    model.inquiryDock.handleDockKey(.right, isRepeat: false)
    return model
  }

  static func harnessComposerSlashModel() -> HarnessStreamModel {
    makeLiveStreamModel(
      inquiries: [],
      hasRunningTurn: true,
      queuedHumanInputs: [
        "完了後に docs/spec/agent/harness-stream.md の確認もお願いします。",
        "Dark / Light 両方の PNG を撮影して差分を確認してください。",
      ],
      actions: HarnessStreamActions(loadTrustedSkills: { _ in Self.harnessSampleSlashSkills() })
    )
  }

  static func harnessModelPaletteModel(withError: Bool = true) -> HarnessModelPaletteModel {
    let choice = HarnessModelChoice(
      configId: "model",
      currentValue: "claude-opus-4-6",
      options: [
        HarnessACPSelectOption(value: "claude-opus-4-6", name: "Claude Opus 4.6"),
        HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Claude Sonnet 4.6"),
        HarnessACPSelectOption(value: "claude-haiku-4-5", name: "Claude Haiku 4.5"),
      ]
    )
    let palette = HarnessModelPaletteModel(
      workspaceId: UUID(),
      tabId: 1,
      snapshot: HarnessModelPaletteModel.Snapshot(
        kind: .claude,
        currentModel: "claude-opus-4-6",
        choice: choice,
        blocker: nil
      ),
      localization: LocalizationStore(language: .ja)
    )
    if withError {
      palette.setError("モデル「unknown-model」は現在の選択肢に存在しません。")
    }
    return palette
  }

  static func harnessApprovalPolicyPaletteModel(
    kind: HarnessAgentKind = .claude,
    currentPolicy: HarnessApprovalPolicy = .auto,
    withError: Bool = false,
    blocker: HarnessApprovalPolicySwitchBlocker? = nil,
    hasRunningNextTurnApprovalSession: Bool = false
  ) -> HarnessApprovalPolicyPaletteModel {
    let palette = HarnessApprovalPolicyPaletteModel(
      workspaceId: UUID(),
      tabId: 1,
      snapshot: HarnessApprovalPolicyPaletteModel.Snapshot(
        kind: kind,
        currentPolicy: currentPolicy,
        blocker: blocker,
        hasRunningNextTurnApprovalSession: hasRunningNextTurnApprovalSession
      ),
      localization: LocalizationStore(language: .ja)
    )
    if withError {
      palette.setError("親セッション（\(kind.rawValue)）は承認ポリシー「確認なし」に対応するモードを備えていません。")
    }
    return palette
  }

  static func harnessApprovalPolicyNextTurnDowngradeModel() -> HarnessStreamModel {
    let sessions: [HarnessStreamSessionSummary] = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .codex, parentId: nil, role: nil, roleSource: nil,
        model: "gpt-5.4", state: .working, isConnected: true)
    ]
    let entriesBySession: [String: [HarnessEntry]] = [
      "s1": [
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "リファクタリングと全テストの修正を進めてください",
            shown: "リファクタリングと全テストの修正を進めてください")
        ]),
        .approvalPolicy(
          HarnessApprovalPolicyEntry(
            result: .switched,
            policy: .ask,
            requestedMode: "workspace-write",
            appliedMode: "workspace-write",
            error: nil,
            appliesOnNextTurn: true
          )
        ),
        .message(
          text: "現在のターンは開始時のモードのまま継続中です。次ターンから `確認あり` が適用されます。"),
      ]
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: sessions,
      entriesBySession: entriesBySession,
      inquiries: [],
      approvalPolicy: .ask,
      hasUnappliedStrictApprovalDowngrade: true,
      previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt
    )
    model.configurePreviewInteraction(
      isLive: true,
      hasRunningTurn: true,
      approvalPolicy: .ask,
      hasUnappliedStrictApprovalDowngrade: true
    )
    return model
  }

  static func harnessApprovalPolicyNeverModel() -> HarnessStreamModel {
    let base = harnessRichStreamModel()
    let entriesBySession: [String: [HarnessEntry]] = [
      "s1": [
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "テストとビルドを通して確認してください",
            shown: "テストとビルドを通して確認してください")
        ]),
        .approvalPolicy(
          HarnessApprovalPolicyEntry(
            result: .switched,
            policy: .never,
            requestedMode: "bypassPermissions",
            appliedMode: "bypassPermissions",
            error: nil
          )
        ),
        .autoApproved(title: "Bash swift test --filter HarnessEngineTests"),
        .message(
          text: """
            この会話は `確認なし` へ切り替えられ、保留中の許可要求も自動承認して続行しました。
            - ステータス行に警告アイコン付きの赤系ピルが表示されます。
            - クリックすると承認ポリシーパレットからいつでも `自動判定` や `確認あり` へ戻せます。
            """),
      ]
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: base.sessions,
      entriesBySession: entriesBySession,
      inquiries: [],
      approvalPolicy: .never,
      previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt
    )
    model.configurePreviewInteraction(
      isLive: true,
      hasRunningTurn: false,
      approvalPolicy: .never
    )
    return model
  }

  static func harnessSessionsPaletteModel(
    activeSessionId: String = "s6"
  ) -> HarnessSessionsPaletteModel {
    HarnessSessionsPaletteModel(
      workspaceId: UUID(),
      tabId: 1,
      snapshot: HarnessSessionsPaletteModel.Snapshot(
        sessions: harnessSampleSessions(),
        inquiries: harnessSampleInquiries(),
        activeSessionId: activeSessionId
      ),
      localization: LocalizationStore(language: .ja)
    )
  }

  static func makeLiveStreamModel(
    inquiries: [HarnessInquiry],
    hasRunningTurn: Bool,
    isModelSwitching: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    isApprovalPolicySwitching: Bool = false,
    queuedHumanInputs: [String] = [],
    actions: HarnessStreamActions = .none
  ) -> HarnessStreamModel {
    let base = harnessRichStreamModel()
    let entriesBySession: [String: [HarnessEntry]] = [
      "s1": [
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .skill, summary: "/ship",
            shown: "/ship 確認・許可ドックと入力欄を単一ストリーム画面へ統合する")
        ]),
        .message(
          text: """
            `HarnessInquiryDockModel` と `HarnessComposerModel` を独立モデルとして分離し、下段スロットへ組み込みました。
            - 実 `firstResponder` を単一真実源としてフォーカス域を分離します。
            - `s5` からの確認と実行許可待ちが届いています。
            """),
      ]
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: base.sessions,
      entriesBySession: entriesBySession,
      inquiries: inquiries,
      approvalPolicy: approvalPolicy,
      isApprovalPolicySwitching: isApprovalPolicySwitching,
      previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt,
      actions: actions
    )
    model.configurePreviewInteraction(
      isLive: true,
      hasRunningTurn: hasRunningTurn,
      isModelSwitching: isModelSwitching,
      approvalPolicy: approvalPolicy,
      isApprovalPolicySwitching: isApprovalPolicySwitching,
      queuedHumanInputs: queuedHumanInputs
    )
    return model
  }
}
