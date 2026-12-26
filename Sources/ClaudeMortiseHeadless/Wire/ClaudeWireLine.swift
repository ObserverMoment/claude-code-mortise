import ClaudeMortise

nonisolated enum ClaudeWireLine {
  static let initialize: WireJSON = ["subtype": "initialize"]
  static let readSettings: WireJSON = ["subtype": "get_settings"]
  static let interrupt: WireJSON = ["subtype": "interrupt"]
  static let readUsage: WireJSON = ["subtype": "get_usage", "skip_behaviors": true]
  static let unsupportedRequest = "This app does not support that request."

  static func setModel(_ model: String) -> WireJSON {
    ["subtype": "set_model", "model": .string(model)]
  }

  static func setEffort(_ effort: String) -> WireJSON {
    ["subtype": "apply_flag_settings", "settings": ["effortLevel": .string(effort)]]
  }

  static func setPermissionMode(_ mode: String) -> WireJSON {
    ["subtype": "set_permission_mode", "mode": .string(mode)]
  }

  static func rename(_ title: String) -> WireJSON {
    ["subtype": "rename_session", "title": .string(title)]
  }

  static func turnOnRemoteControl(name: String?) -> WireJSON {
    let request: WireJSON = ["subtype": "remote_control", "enabled": true]

    return request.setting(name.map(WireJSON.string), forKey: "name")
  }

  static let turnOffRemoteControl: WireJSON = ["subtype": "remote_control", "enabled": false]

  static func takeBack(messageID: String) -> WireJSON {
    ["subtype": "rewind_conversation", "target_message_uuid": .string(messageID), "if_unanswered": true]
  }

  static func request(id: String, _ request: WireJSON) -> String {
    let message: WireJSON = ["type": "control_request", "request_id": .string(id), "request": request]

    return message.encodedLine
  }

  static func answer(requestID: String, _ answer: WireJSON) -> String {
    let message: WireJSON = [
      "type": "control_response",
      "response": ["subtype": "success", "request_id": .string(requestID), "response": answer],
    ]

    return message.encodedLine
  }

  static func refusal(requestID: String) -> String {
    let message: WireJSON = [
      "type": "control_response",
      "response": ["subtype": "error", "request_id": .string(requestID), "error": .string(unsupportedRequest)],
    ]

    return message.encodedLine
  }

  static func userMessage(_ text: String, images: [AgentImage], id: String) -> String {
    let textBlocks: [WireJSON] = text.isEmpty ? [] : [["type": "text", "text": .string(text)]]
    let message: WireJSON = [
      "type": "user",
      "uuid": .string(id),
      "message": ["role": "user", "content": .array(textBlocks + images.map(imageBlock))],
      "parent_tool_use_id": .null,
      "session_id": "",
    ]

    return message.encodedLine
  }

  private static func imageBlock(_ image: AgentImage) -> WireJSON {
    [
      "type": "image",
      "source": [
        "type": "base64",
        "media_type": .string(image.mediaType),
        "data": .string(image.data.base64EncodedString()),
      ],
    ]
  }
}
