import Foundation
import OrbeJobCore

extension JobGuide {
  struct Example {
    let title: String
    let tool: String
    let definition: JSONValue

    init(_ title: String, tool: String, _ json: String) {
      guard let definition = try? JSONValue(json: Data(json.utf8)) else {
        preconditionFailure("例は JSON で書く: \(title)")
      }
      self.title = title
      self.tool = tool
      self.definition = definition
    }
  }

  static let examples = [
    businessCalendar, nightlyFix, deploy, followMain, investigateFailure,
  ]

  private static let businessCalendar = Example(
    "営業日のカレンダー",
    tool: "calendar_set",
    #"""
    {
      "id": "jp-business",
      "closedWeekdays": ["sat", "sun"],
      "nationalHolidays": "japan",
      "closedDays": ["2026-12-29", "2026-12-30", "2026-12-31"],
      "dayBoundary": "04:00",
      "timeZone": "Asia/Tokyo"
    }
    """#)

  private static let nightlyFix = Example(
    "営業日の夜にテストし、失敗したら AI が直して見直す。もう一度テストし、"
      + "問題が無ければ新しいブランチを push する。直せなければ失敗で終わり、知らせる",
    tool: "job_set",
    #"""
    {
      "id": "nightly-fix",
      "triggers": [
        {
          "id": "night",
          "kind": "schedule",
          "calendar": "jp-business",
          "rule": {"kind": "everyBusinessDay", "at": ["22:00"]}
        }
      ],
      "location": {"kind": "worktree", "base": "origin/main"},
      "harness": {"approvalPolicy": "auto", "interactionPolicy": "fail"},
      "steps": [
        {
          "id": "test",
          "kind": "command",
          "shell": "make test 2>&1",
          "timeoutSeconds": 1800,
          "allowFailure": true
        },
        {
          "id": "fix",
          "kind": "harness",
          "dependsOn": ["test"],
          "on": "failed",
          "prompt": "テストが失敗しています。直してコミットしてください。\n{{steps.test.output}}"
        },
        {
          "id": "review",
          "kind": "harness",
          "dependsOn": ["fix"],
          "continueFrom": "fix",
          "prompt": "直したコミットを見直し、問題が無ければ {\"ok\": true}、あれば {\"ok\": false} だけを返してください。"
        },
        {
          "id": "retest",
          "kind": "command",
          "dependsOn": ["review"],
          "shell": "make test 2>&1",
          "timeoutSeconds": 1800
        },
        {
          "id": "push",
          "kind": "command",
          "dependsOn": ["retest"],
          "env": {"OK": "{{steps.review.json.ok}}"},
          "shell": "[ \"$OK\" = true ] && [ -z \"$(git status --porcelain | tee /dev/stderr)\" ] \#
    && [ -n \"$(git rev-list origin/main..HEAD)\" ] && git push origin HEAD"
        }
      ]
    }
    """#)

  private static let deploy = Example(
    "イベントで受けた環境のブランチへ main を反映する。進んだコミットの数を JSON "
      + "で次のステップへ渡し、進んでいなければ何もしない。どう終わっても記録する",
    tool: "job_set",
    #"""
    {
      "id": "deploy",
      "params": {"env": {"default": "staging"}},
      "triggers": [
        {
          "id": "requested",
          "kind": "customEvent",
          "event": "deploy-requested",
          "when": "trigger.payload.env in ['staging','production']"
        }
      ],
      "location": {"kind": "worktree", "base": "origin/main"},
      "concurrency": {"kind": "queue"},
      "resources": ["deploy-target"],
      "waitTimeoutSeconds": 3600,
      "steps": [
        {
          "id": "check",
          "kind": "command",
          "env": {"TARGET": "{{trigger.payload.env ?? params.env}}"},
          "shell": "case \"$TARGET\" in staging|production) ;; \#
    *) echo \"unknown env: $TARGET\" >&2; exit 1;; esac && git fetch -q origin \"refs/heads/$TARGET\" \#
    && count=$(git rev-list --count FETCH_HEAD..HEAD) \#
    && printf '{\"commits\": %d}' \"$count\" > \"$ORBE_JOB_OUTPUT\""
        },
        {
          "id": "deploy",
          "kind": "command",
          "dependsOn": ["check"],
          "when": "steps.check.json.commits > 0",
          "command": "git",
          "args": ["push", "origin", "HEAD:refs/heads/{{trigger.payload.env ?? params.env}}"],
          "retry": {"count": 2, "delaySeconds": 30}
        },
        {
          "id": "record",
          "kind": "command",
          "dependsOn": ["deploy"],
          "join": "allSettled",
          "env": {"STATUS": "{{steps.deploy.status}}"},
          "shell": "echo \"deploy: $STATUS\" >> \"$ORBE_JOB_ARTIFACTS/result.txt\""
        }
      ]
    }
    """#)

  private static let followMain = Example(
    "main が進んだら、昼の間に別のジョブを呼ぶ（夜に進んだ分は朝に呼ぶ）",
    tool: "job_set",
    #"""
    {
      "id": "follow-main",
      "concurrency": {"kind": "queue"},
      "triggers": [
        {
          "id": "main-moved",
          "kind": "watchCommand",
          "command": "git",
          "args": ["ls-remote", "origin", "refs/heads/main"],
          "intervalSeconds": 300,
          "on": "outputChanged",
          "activeHours": {"from": "09:00", "to": "19:00"}
        }
      ],
      "steps": [{"id": "deploy", "kind": "subjob", "job": "deploy", "params": {"env": "staging"}}]
    }
    """#)

  private static let investigateFailure = Example(
    "別のジョブが失敗したら、AI が原因を調べる",
    tool: "job_set",
    #"""
    {
      "id": "investigate-deploy",
      "notify": "always",
      "triggers": [{"id": "failed", "kind": "jobCompleted", "job": "deploy", "on": "failed"}],
      "steps": [
        {
          "id": "investigate",
          "kind": "harness",
          "prompt": "ジョブ deploy の実行 {{trigger.payload.runId ?? '（手動の起動）'}} が失敗しました。job_run_get \#
    と job_run_log で理由と出力を読み、原因と直し方をまとめてください。ファイルとジョブの定義は変えず、\#
    ジョブの起動とやり直しもしないでください。"
        }
      ]
    }
    """#)
}
