import Foundation

@testable import Orbe

@MainActor
extension DesignSceneFixtures {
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
          title: "swift test --filter HarnessStreamTests",
          kind: "execute",
          options: [
            HarnessACPPermissionOption(
              optionId: "allow_once", name: "今回のみ許可", kind: .allowOnce),
            HarnessACPPermissionOption(
              optionId: "allow_always", name: "常に許可", kind: .allowAlways),
            HarnessACPPermissionOption(
              optionId: "reject_once", name: "拒否", kind: .rejectOnce),
          ],
          materials: HarnessPermissionMaterials(
            command: "swift test --filter HarnessStreamTests",
            content: [
              .diff(
                path:
                  "Sources/Orbe/Features/Harness/ExtensionCatalog/HarnessExtensionCatalogLoader.swift",
                oldText: harnessDiffSample.old,
                newText: harnessDiffSample.new
              )
            ],
            rawInput: .object(["command": .string("swift test --filter HarnessStreamTests")])
          )
        )
      )
    )
  }

  static func harnessCommandPermissionModel(note: String? = nil) -> HarnessStreamModel {
    let command =
      "swift build --build-tests &&\n  swift test --skip-build --filter HarnessStreamTests"
    return harnessPermissionModel(
      title: HarnessTextSanitizer.sanitizeApprovalSingleLine(
        command, limit: HarnessTextSanitizer.maxToolTitleLimit),
      kind: "execute", command: command,
      content: note.map { [.text($0)] } ?? [],
      rawInput: .object([
        "command": .string(command), "description": note.map { .string($0) } ?? .null,
      ]))
  }

  static func harnessLargeDiffPermissionModel() -> HarnessStreamModel {
    let path = "Sources/Orbe/Features/Harness/StreamUI/HarnessStreamRow.swift"
    func lines(_ suffix: String) -> String {
      (1...520).map { "  static let row\($0) = HarnessStreamRow(index: \($0)\(suffix))\n" }.joined()
    }
    return harnessPermissionModel(
      title: path, kind: "edit",
      content: [.diff(path: path, oldText: lines(""), newText: lines(", isPinned: false"))],
      rawInput: .object(["file_path": .string(path)]))
  }

  private static func harnessPermissionModel(
    title: String, kind: String, command: String? = nil, content: [HarnessACPToolContent],
    rawInput: HarnessJSONValue
  ) -> HarnessStreamModel {
    makeLiveStreamModel(
      inquiries: [
        HarnessInquiry(
          id: "p-materials", sessionId: "s1",
          kind: .permission(
            HarnessPermissionInquiry(
              toolCallId: "tc-materials", title: title, kind: kind,
              options: [
                HarnessACPPermissionOption(optionId: "allow_once", name: "Yes", kind: .allowOnce),
                HarnessACPPermissionOption(optionId: "reject_once", name: "No", kind: .rejectOnce),
              ],
              materials: HarnessPermissionMaterials(
                command: command, content: content, rawInput: rawInput))))
      ],
      hasRunningTurn: true)
  }

  static func harnessSampleSlashSkills() -> [HarnessExtensionRuntimeSkill] {
    [
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "plan"), source: .repository,
        directoryPath: "/repo/.orbe/skills/plan",
        description: "orbe 向け計画作成（docs/spec 更新と preview 確認を含む）",
        body: "plan body", overridesUser: true),
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "visual-check"), source: .repository,
        directoryPath: "/repo/.orbe/skills/visual-check",
        description: "in-process preview と flow で描画を検証する",
        body: "check body", overridesUser: false),
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "ship"), source: .user,
        directoryPath: "/Users/demo/orbe/skills/ship", description: "調査からマージまでを一気通貫で進める",
        body: "ship body", overridesUser: false),
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "review"), source: .user,
        directoryPath: "/Users/demo/orbe/skills/review", description: "変更差分を複数観点でレビューし採否案を返す",
        body: "review body", overridesUser: false),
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
      actions: harnessSlashActions()
    )
  }

  static func harnessApprovalPolicyNextTurnDowngradeModel() -> HarnessStreamModel {
    let sessions: [HarnessStreamSessionSummary] = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .codex, parentId: nil, agent: nil, agentSource: nil,
        model: "gpt-5.4", state: .working)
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
          text: "現在のターンは開始時のモードのまま継続中です。次ターンから `Ask` が適用されます。"),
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
            この会話は `Allow all` へ切り替えられ、保留中の許可要求も自動承認して続行しました。
            - ツールバーの `Allow all` がアンバーの文字で表示されます。
            - クリックすると承認ポリシーポップオーバーからいつでも `Auto` や `Ask` へ戻せます。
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
