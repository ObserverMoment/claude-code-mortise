import Foundation

nonisolated extension AgentPresenceOSC {
  static let questionKind = "question"
  static let answerKind = "answer"
  public static let questionBodyKey = "tool_input"
  public static let answerBodyKey = "tool_response"
  static let objectBodyByteBudget = 16_384

  public static func isQuestionMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(questionKind)
  }

  public static func isAnswerMetadata(_ metadata: String) -> Bool {
    parseFields(metadata)?[Substring(kindField)] == Substring(answerKind)
  }

  public static func parseQuestionChunk(id: String, metadata: String) -> MailChunk? {
    parseChunk(id: id, metadata: metadata, kind: questionKind)
  }

  public static func parseAnswerChunk(id: String, metadata: String) -> MailChunk? {
    parseChunk(id: id, metadata: metadata, kind: answerKind)
  }

  public static func decodeObjectBody(_ base64: String) -> String? {
    guard let data = Data(base64Encoded: base64),
      let object = try? JSONSerialization.jsonObject(with: data), object is [String: Any],
      let text = String(data: data, encoding: .utf8)
    else { return nil }

    return text
  }

  static func emitQuestionShell() -> String {
    emitObjectChunkedShell(kind: questionKind, objectKey: questionBodyKey)
  }

  static func emitAnswerShell() -> String {
    emitObjectChunkedShell(kind: answerKind, objectKey: answerBodyKey)
  }

  static func emitObjectChunkedShell(
    kind: String, objectKey: String, byteBudget: Int = objectBodyByteBudget, fallback: String? = nil,
    id: String = sessionReportID
  ) -> String {
    let extract =
      #"printf '%s' "$__in" | LC_ALL=C awk -v key="\#(objectKey)" "#
      + #"-v budget=\#(byteBudget) '\#(objectExtractAwk)'"#
    return emitChunkedShell(kind: kind, extract: extract, fallback: fallback, id: id)
  }

  static let objectExtractAwk =
    #"function ws(c){return c==" "||c=="\t"||c=="\n"||c=="\r"}"#
    + #"{d=d $0}END{p="\"" key "\"";i=index(d,p);if(i==0)exit;i+=length(p);n=length(d);"#
    + #"while(i<=n&&ws(substr(d,i,1)))i++;if(substr(d,i,1)!=":")exit;i++;"#
    + #"while(i<=n&&ws(substr(d,i,1)))i++;if(substr(d,i,1)!="{")exit;"#
    + #"s=i;k=0;q=0;e=0;while(i<=n){c=substr(d,i,1);i++;"#
    + #"if(q){if(e)e=0;else if(c=="\\")e=1;else if(c=="\"")q=0}"#
    + #"else if(c=="\"")q=1;else if(c=="{")k++;else if(c=="}"){k--;if(k==0)break}"#
    + #"if(i-s>budget+0)exit}if(k!=0)exit;printf "%s",substr(d,s,i-s)}"#
}
