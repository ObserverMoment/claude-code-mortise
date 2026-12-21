import Testing

@testable import ClaudeMortiseHeadless

struct WireJSONTests {
  @Test func encodesOnOneLineWithSortedKeysAndPlainSlashes() {
    let json: WireJSON = ["b": ["path": "/tmp/a"], "a": ["x", true, .null]]

    #expect(json.encodedLine == #"{"a":["x",true,null],"b":{"path":"/tmp/a"}}"#)
  }

  @Test func whatItEncodesItParsesBack() {
    let json: WireJSON = ["text": "a\u{2028}b\n", "count": .number(2.5), "done": false, "items": [.null, "x"]]

    #expect(WireJSON.parse(line: json.encodedLine) == json)
  }

  @Test func aWholeNumberTooBigForADoubleSurvivesTheRoundTrip() {
    let line = #"{"message_id":1234567890123456789}"#

    #expect(WireJSON.parse(line: line)?.encodedLine == line)
  }
}
