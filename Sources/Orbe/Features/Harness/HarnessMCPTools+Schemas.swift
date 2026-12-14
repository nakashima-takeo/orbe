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

  static var skillDefinition: HarnessJSONValue {
    .object([
      "name": .string("Skill"),
      "description": .string("スキルの本文（手順と制約）を読み込みます。"),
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
        "役割を指定して子エージェントを起動するか、既存の子エージェントへ続行メッセージを送ります。"
          + "受付結果のみを即時に返し、子の報告や質問は次のメッセージで届きます。"
      ),
      "inputSchema": .object([
        "type": .string("object"),
        "properties": .object([
          "prompt": stringProperty("子エージェントへの依頼またはメッセージ"),
          "role": stringProperty("新規起動する子エージェントの役割名"),
          "skill": stringProperty("新規起動する子エージェントへ渡すスキル名"),
          "group": stringProperty("報告をまとめて受け取るグループ名（空文字不可）", minLength: 1),
          "resume": stringProperty("続行メッセージを送る既存の子エージェント識別子"),
        ]),
        "required": .array([.string("prompt")]),
        "additionalProperties": .bool(false),
      ]),
    ])
  }

  static var askParentDefinition: HarnessJSONValue {
    .object([
      "name": .string("AskParent"),
      "description": .string(
        "親エージェントへ質問します。受付結果のみを即時に返し、回答は次のメッセージで届きます。"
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
