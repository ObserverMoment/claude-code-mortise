import Foundation
import Testing

@testable import ClaudeMortise

struct MailAssemblerTests {
  static func chunks(for text: String, id: String = "42", width: Int = 8) -> [AgentPresenceOSC.MailChunk] {
    let json = (try? JSONEncoder().encode(text)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    let raw = String(json.dropFirst().dropLast())
    let base64 = Array(Data(raw.utf8).base64EncodedString())
    let slices = stride(from: 0, to: base64.count, by: width).map { String(base64[$0..<min($0 + width, base64.count)]) }
    return slices.enumerated().map { index, slice in
      AgentPresenceOSC.MailChunk(agent: "claude", messageID: id, index: index + 1, total: slices.count, body: slice)
    }
  }

  @Test func promptChunksParseOnlyAsPrompt() {
    let metadata = "kind=prompt;id=42;seq=1;total=1;body=QQ=="
    #expect(AgentPresenceOSC.isPromptMetadata(metadata))
    #expect(!AgentPresenceOSC.isMailMetadata(metadata))
    #expect(AgentPresenceOSC.parsePromptChunk(id: "claude", metadata: metadata)?.body == "QQ==")
    #expect(AgentPresenceOSC.parseMailChunk(id: "claude", metadata: metadata) == nil)
    let mail = metadata.replacing("kind=prompt", with: "kind=mail")
    #expect(AgentPresenceOSC.parsePromptChunk(id: "claude", metadata: mail) == nil)
  }

  @Test func reassemblesChunksInAnyOrder() {
    let text = "Done.\n\n- fixed `a`\n- \"quoted\" and ünïcödé 🎉"
    var assembler = MailAssembler()
    let chunks = Self.chunks(for: text)
    #expect(chunks.count > 3)

    let shuffled = [chunks[0]] + chunks.dropFirst().reversed()
    var completed: MailAssembler.Completed?
    for chunk in shuffled {
      let result = assembler.accept(chunk)
      if result != nil { completed = result }
    }

    #expect(completed == MailAssembler.Completed(agent: "claude", body: text))
  }

  @Test func aTranscriptEntrySentAgainIsDeliveredOnce() {
    var assembler = MailAssembler()
    let entry = "79546169-9f07-4154-8d1f-da1883e73fd3"
    let first = Self.chunks(for: "A long comparison.", id: entry)
    #expect(first.compactMap { assembler.accept($0) }.map(\.body) == ["A long comparison."])
    #expect(first.compactMap { assembler.accept($0) }.isEmpty)
  }

  @Test func aMessageUnderANumericIDIsDeliveredEveryTime() {
    var assembler = MailAssembler()
    for _ in 0..<2 {
      #expect(Self.chunks(for: "Done.", id: "4242").compactMap { assembler.accept($0) }.map(\.body) == ["Done."])
    }
  }

  @Test func anEntryThatFailedToDecodeIsDeliveredWhenSentAgain() {
    var assembler = MailAssembler()
    let entry = "e-1"
    let broken = AgentPresenceOSC.MailChunk(agent: "claude", messageID: entry, index: 1, total: 1, body: "!!!")
    #expect(assembler.accept(broken) == nil)
    #expect(Self.chunks(for: "Hello.", id: entry).compactMap { assembler.accept($0) }.map(\.body) == ["Hello."])
  }

  @Test func onlyTheNewestDeliveredEntriesAreRemembered() {
    var assembler = MailAssembler()
    let ids = (0...MailAssembler.maxDeliveredEntries).map { "e-\($0)" }
    for id in ids { _ = assembler.accept(Self.chunks(for: "x", id: id, width: 100)[0]) }
    #expect(assembler.accept(Self.chunks(for: "x", id: ids[1], width: 100)[0]) == nil)
    #expect(assembler.accept(Self.chunks(for: "x", id: ids[0], width: 100)[0])?.body == "x")
    #expect(assembler.accept(Self.chunks(for: "x", id: ids.last!, width: 100)[0]) == nil)
  }

  @Test(arguments: [[0, 3, 1, 4, 2, 5], [0, 1, 3, 2, 4, 5]])
  func twoInterleavedCopiesOfAnEntryAreDeliveredOnceIntact(order: [Int]) throws {
    let text = "A reply long enough to need three chunks on the wire."
    let base64Length = Self.chunks(for: text, width: 10_000)[0].body.count
    let copy = Self.chunks(for: text, id: "e-7", width: (base64Length + 2) / 3)
    try #require(copy.count == 3)
    let bothCopies = copy + copy
    var assembler = MailAssembler()
    #expect(order.compactMap { assembler.accept(bothCopies[$0]) }.map(\.body) == [text])
  }

  @Test func singleChunkCompletesAtOnce() {
    var assembler = MailAssembler()
    let chunk = Self.chunks(for: "hi", width: 100)
    #expect(chunk.count == 1)
    #expect(assembler.accept(chunk[0])?.body == "hi")
  }

  @Test func continuationWithoutStartIsDropped() {
    var assembler = MailAssembler()
    let chunks = Self.chunks(for: "a longer message body")
    for chunk in chunks.dropFirst() {
      #expect(assembler.accept(chunk) == nil)
    }
  }

  @Test func startingMoreThanTheCapEvictsTheOldestPartial() {
    var assembler = MailAssembler()
    let messages = (0...MailAssembler.maxPartials).map { Self.chunks(for: "message \($0) body", id: "\($0)") }
    for chunks in messages {
      #expect(chunks.count > 1)
      #expect(assembler.accept(chunks[0]) == nil)
    }

    let oldest = messages[0]
    #expect(oldest.dropFirst().compactMap { assembler.accept($0) }.isEmpty)

    let newest = messages[MailAssembler.maxPartials]
    #expect(
      newest.dropFirst().compactMap { assembler.accept($0) }.map(\.body) == [
        "message \(MailAssembler.maxPartials) body"
      ])
  }

  @Test func freshStartReplacesStalePartial() {
    var assembler = MailAssembler()
    let lost = Self.chunks(for: "first message that never finishes")
    #expect(assembler.accept(lost[0]) == nil)

    let next = Self.chunks(for: "second", id: "42", width: 4)
    var completed: MailAssembler.Completed?
    for chunk in next {
      if let result = assembler.accept(chunk) { completed = result }
    }

    #expect(completed?.body == "second")
  }

  @Test func decodeRecoversFromBudgetCutMidEscape() {
    let raw = #"Hello é world \u00"#
    let base64 = Data(raw.utf8).base64EncodedString()
    #expect(AgentPresenceOSC.decodeMailBody(base64) == "Hello é world ")
  }

  @Test func parsesMailChunkMetadata() {
    let chunk = AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;id=77;seq=2;total=3;body=QUJD")
    #expect(chunk == .init(agent: "claude", messageID: "77", index: 2, total: 3, body: "QUJD"))
    #expect(AgentPresenceOSC.isMailMetadata("kind=mail;id=77;seq=2;total=3;body=QUJD"))
    #expect(!AgentPresenceOSC.isMailMetadata("kind=notify;title=;body=QUJD"))
    #expect(AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;id=77;seq=4;total=3;body=QUJD") == nil)
    #expect(AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;id=77;seq=0;total=3;body=QUJD") == nil)
    #expect(AgentPresenceOSC.parseMailChunk(id: "claude", metadata: "kind=mail;seq=1;total=1;body=QUJD") == nil)
  }

  @Test func objectChunksReassembleToTheirJSONAndRejectAnythingElse() {
    let json = #"{"questions":[{"question":"Q?","options":[]}]}"#
    let base64 = Array(Data(json.utf8).base64EncodedString())
    let slices = stride(from: 0, to: base64.count, by: 10).map { String(base64[$0..<min($0 + 10, base64.count)]) }
    var assembler = MailAssembler(body: .object)

    var completed: MailAssembler.Completed?
    for (index, slice) in slices.enumerated() {
      let metadata = "kind=question;id=7;seq=\(index + 1);total=\(slices.count);body=\(slice)"
      #expect(AgentPresenceOSC.isQuestionMetadata(metadata))
      #expect(!AgentPresenceOSC.isAnswerMetadata(metadata))
      let chunk = AgentPresenceOSC.parseQuestionChunk(id: "claude", metadata: metadata)!
      completed = assembler.accept(chunk)
    }

    #expect(completed == MailAssembler.Completed(agent: "claude", body: json))

    let text = Data(#""hello""#.utf8).base64EncodedString()
    var textAssembler = MailAssembler(body: .object)
    #expect(
      textAssembler.accept(
        AgentPresenceOSC.MailChunk(agent: "claude", messageID: "8", index: 1, total: 1, body: text)) == nil)

    let cut = Data(json.dropLast(2).utf8).base64EncodedString()
    #expect(
      textAssembler.accept(
        AgentPresenceOSC.MailChunk(agent: "claude", messageID: "9", index: 1, total: 1, body: cut)) == nil)
    #expect(
      AgentPresenceOSC.parseAnswerChunk(id: "claude", metadata: "kind=answer;id=1;seq=1;total=1;body=e30=")?.body
        == "e30=")
  }

  @Test func orphanContinuationsDoNotMixIntoALaterMessage() {
    var assembler = MailAssembler()
    let lost = Self.chunks(for: "lost first half", width: 8)
    let next = Self.chunks(for: "next message!!", width: 8)
    #expect(lost.count == 3)
    #expect(next.count == 3)
    #expect(assembler.accept(lost[1]) == nil)
    #expect(assembler.accept(lost[2]) == nil)
    #expect(assembler.accept(next[0]) == nil)

    let completed = next.dropFirst().compactMap { assembler.accept($0) }
    #expect(completed == [MailAssembler.Completed(agent: "claude", body: "next message!!")])
  }

  @Test func orphanContinuationsDoNotEvictAMessageInFlight() {
    var assembler = MailAssembler()
    let inFlight = Self.chunks(for: "message in flight", id: "real")
    #expect(inFlight.count > 1)
    #expect(assembler.accept(inFlight[0]) == nil)

    for index in 0...MailAssembler.maxPartials {
      let orphan = Self.chunks(for: "orphan \(index) body", id: "orphan-\(index)")
      #expect(assembler.accept(orphan[1]) == nil)
    }

    #expect(inFlight.dropFirst().compactMap { assembler.accept($0) }.map(\.body) == ["message in flight"])
  }

  @Test func aChunkIsRecognisedAndParsedOnlyAsItsOwnKind() {
    let kinds = [
      ChunkKind(name: "mail", isKind: AgentPresenceOSC.isMailMetadata, parse: AgentPresenceOSC.parseMailChunk),
      ChunkKind(name: "prompt", isKind: AgentPresenceOSC.isPromptMetadata, parse: AgentPresenceOSC.parsePromptChunk),
      ChunkKind(
        name: "question", isKind: AgentPresenceOSC.isQuestionMetadata, parse: AgentPresenceOSC.parseQuestionChunk),
      ChunkKind(name: "answer", isKind: AgentPresenceOSC.isAnswerMetadata, parse: AgentPresenceOSC.parseAnswerChunk),
      ChunkKind(name: "plan", isKind: AgentPresenceOSC.isPlanMetadata, parse: AgentPresenceOSC.parsePlanChunk),
      ChunkKind(name: "todo", isKind: AgentPresenceOSC.isToDoMetadata, parse: AgentPresenceOSC.parseToDoChunk),
      ChunkKind(
        name: "failure", isKind: AgentPresenceOSC.isTurnFailureMetadata,
        parse: AgentPresenceOSC.parseTurnFailureChunk),
    ]

    for sent in kinds {
      let metadata = "kind=\(sent.name);id=1;seq=1;total=1;body=e30="

      for kind in kinds {
        let isSentKind = kind.name == sent.name
        #expect(kind.isKind(metadata) == isSentKind, "\(sent.name) read as \(kind.name)")
        #expect((kind.parse("claude", metadata)?.body == "e30=") == isSentKind, "\(sent.name) parsed as \(kind.name)")
      }
    }

    for kind in kinds {
      #expect(!kind.isKind("kind=notify;title=QQ==;body=QQ=="))
      #expect(!kind.isKind("event=busy"))
    }
  }

  private struct ChunkKind {
    let name: String
    let isKind: (String) -> Bool
    let parse: (String, String) -> AgentPresenceOSC.MailChunk?
  }

  private static func toDoMetadata(sending object: String, id: String, width: Int = 12) -> [String] {
    let base64 = Array(Data(object.utf8).base64EncodedString())
    let slices = stride(from: 0, to: base64.count, by: width).map { String(base64[$0..<min($0 + width, base64.count)]) }

    return slices.enumerated().map { index, slice in
      "kind=todo;id=\(id);seq=\(index + 1);total=\(slices.count);body=\(slice)"
    }
  }

  @Test func toDoReportsSentSideBySideUnderTheirOwnIDsBothArriveWhole() {
    let started = #"{"taskId":"1","status":"in_progress"}"#
    let renamed = #"{"taskId":"2","subject":"Write tests"}"#
    let startedChunks = Self.toDoMetadata(sending: started, id: "4101")
    let renamedChunks = Self.toDoMetadata(sending: renamed, id: "4102")
    #expect(startedChunks.count > 1)
    #expect(startedChunks.count == renamedChunks.count)

    var assembler = MailAssembler(body: .object)
    let interleaved = zip(startedChunks, renamedChunks).flatMap { [$0, $1] }
    let completed =
      interleaved
      .compactMap { AgentPresenceOSC.parseToDoChunk(id: "claude", metadata: $0) }
      .compactMap { assembler.accept($0) }

    #expect(
      completed == [
        MailAssembler.Completed(agent: "claude", body: started),
        MailAssembler.Completed(agent: "claude", body: renamed),
      ])
  }
}
