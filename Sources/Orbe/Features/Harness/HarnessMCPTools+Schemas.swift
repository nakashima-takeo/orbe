import Foundation

extension HarnessMCPToolRegistry {
  static func stringProperty(_ description: String, minLength: Int64? = nil)
    -> HarnessJSONValue
  {
    var dict: [String: HarnessJSONValue] = [
      "type": .string("string"),
      "description": .string(description),
    ]
    if let minLength { dict["minLength"] = .int(minLength) }
    return .object(dict)
  }

  private static let repliesToSessionNote =
    "返事は会話の本体へ届くため、CLI 自身のサブエージェントからは使用しないでください。"

  static var skillDefinition: HarnessJSONValue {
    .object([
      "name": .string("Skill"),
      "description": .string("「使えるスキル」に記載されたスキルの本文（手順と制約）を読み込みます。"),
      "inputSchema": .object([
        "type": .string("object"),
        "properties": .object([
          "skill": stringProperty("スキル名"),
          "args": stringProperty("スキルへ渡す引数"),
        ]),
        "required": .array([.string("skill")]),
        "additionalProperties": .bool(false),
      ]),
    ])
  }

  static var agentDefinition: HarnessJSONValue {
    .object([
      "name": .string("Agent"),
      "description": .string(
        "子エージェントを新規起動するか、既存の子エージェントへ続行メッセージを送ります。"
          + "新規起動では cli・model を省略でき、省略時はフォールバック優先順で起動先を決めます。"
          + "指定した起動先が利用できない場合はフォールバック優先順の候補へ切り替え、実際の起動先を応答で返します。"
          + "受付結果のみを即時に返し、子の報告や質問は次のメッセージで届きます。"
          + repliesToSessionNote
      ),
      "inputSchema": .object([
        "type": .string("object"),
        "properties": .object([
          "prompt": stringProperty("子エージェントへの依頼またはメッセージ"),
          "agent": stringProperty(
            "新規起動する子エージェントの名前（`<plugin>:<agent>` も可。省略時はエージェント指定なしで起動）"),
          "cli": cliProperty(
            "新規起動する子エージェントで優先する CLI（利用できない場合はフォールバック優先順の候補へ切り替える）"),
          "model": stringProperty(
            "新規起動する子エージェントで優先するモデル ID（利用できない場合はフォールバック優先順の候補へ切り替え、選択肢にない場合は失敗を返す）",
            minLength: 1),
          "effort": stringProperty(
            "新規起動する子エージェントの effort（推論の深さ）。model と一緒に指定する（選べる値はモデルごとに違う）。"
              + "選択肢にない値を指定すると失敗する。フォールバック優先順の候補へ切り替わった場合、指定した effort は使われない",
            minLength: 1),
          "skill": stringProperty("新規起動する子エージェントへ渡すスキル名"),
          "group": stringProperty("報告をまとめて受け取るグループ名（空文字不可）", minLength: 1),
          "resume": stringProperty(
            "続行メッセージを送る既存の子エージェント識別子（agent・cli・model・effort・skill と同時に指定不可）"),
        ]),
        "required": .array([.string("prompt")]),
        "additionalProperties": .bool(false),
      ]),
    ])
  }

  static func cliProperty(_ description: String) -> HarnessJSONValue {
    .object([
      "type": .string("string"),
      "enum": .array(HarnessAgentKind.allCases.map { .string($0.rawValue) }),
      "description": .string(description),
    ])
  }

  static var listModelsDefinition: HarnessJSONValue {
    .object([
      "name": .string(listModelsToolName),
      "description": .string(
        "各 CLI（claude・codex・agy）の利用可否・選べるモデル・モデルごとに選べる effort・利用枠の残量を JSON で返します。"
          + "モデル一覧か effort の候補が未取得の CLI については、取得してから返します。"
          + "モデルの efforts は選べる effort の値です。空の配列は effort を変えられないモデルであることを、項目がないことは候補が未取得であることを示します。"
          + "Agent で cli・model・effort を指定する前の確認に使用してください。"
      ),
      "inputSchema": .object([
        "type": .string("object"),
        "properties": .object([
          "cli": cliProperty("対象を 1 つの CLI に絞る場合の CLI 名"),
          "refresh": .object([
            "type": .string("boolean"),
            "description": .string(
              "true ならモデル一覧・effort の候補・利用枠を取り直します。省略時は未取得のモデル一覧・effort の候補と期限切れの利用枠だけを取得します。"
            ),
          ]),
        ]),
        "required": .array([]),
        "additionalProperties": .bool(false),
      ]),
    ])
  }

  static var askParentDefinition: HarnessJSONValue {
    .object([
      "name": .string("AskParent"),
      "description": .string(
        "親エージェントへ質問します。受付結果のみを即時に返し、回答は次のメッセージで届きます。"
          + repliesToSessionNote
      ),
      "inputSchema": .object([
        "type": .string("object"),
        "properties": .object([
          "question": stringProperty("親エージェントへの質問文")
        ]),
        "required": .array([.string("question")]),
        "additionalProperties": .bool(false),
      ]),
    ])
  }

  static var askUserDefinition: HarnessJSONValue {
    .object([
      "name": .string("AskUserQuestion"),
      "description": .string(
        "利用者へ選択肢付きの質問をします。受付結果のみを即時に返し、回答は次のメッセージで届きます。"
          + repliesToSessionNote
      ),
      "inputSchema": .object([
        "type": .string("object"),
        "properties": .object([
          "questions": .object([
            "type": .string("array"),
            "minItems": .int(1),
            "description": .string("利用者への質問一覧"),
            "items": .object([
              "type": .string("object"),
              "properties": .object([
                "question": stringProperty("質問文"),
                "header": stringProperty("質問の短い見出し"),
                "options": .object([
                  "type": .string("array"),
                  "description": .string("選択肢一覧"),
                  "items": .object([
                    "type": .string("object"),
                    "properties": .object([
                      "label": stringProperty("選択肢の表示名"),
                      "description": stringProperty("選択肢の説明"),
                    ]),
                    "required": .array([.string("label"), .string("description")]),
                    "additionalProperties": .bool(false),
                  ]),
                ]),
                "multiSelect": .object([
                  "type": .string("boolean"),
                  "description": .string("複数選択の可否"),
                ]),
              ]),
              "required": .array([
                .string("question"),
                .string("header"),
                .string("options"),
                .string("multiSelect"),
              ]),
              "additionalProperties": .bool(false),
            ]),
          ])
        ]),
        "required": .array([.string("questions")]),
        "additionalProperties": .bool(false),
      ]),
    ])
  }
}
