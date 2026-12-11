import Foundation
import Testing
@testable import TinkerCore

// Messages as a live dictation server sent them (2026-11-21), trimmed of fields the client ignores
// where noted.

@Test func theServersMessagesParse() {
    let ready = #"{"type":"ready","sample_rate":16000,"partial_ms":560,"silence_ms":900,"engine":"nemotron-speech-streaming-en-0.6b@vulkan","features":[],"vad":"rms"}"#
    #expect(DictationServerMessage.parse(ready) == .ready(engine: "nemotron-speech-streaming-en-0.6b@vulkan"))

    let partial = #"{"type":"partial","revision":2,"text":"Can you send me the notes","t0":3.56,"t1":5.24}"#
    #expect(DictationServerMessage.parse(partial) == .partial(text: "Can you send me the notes", revision: 2, start: 3.56))

    let final = #"{"type":"final","seq":1,"text":"Can you send me the notes after?","t0":3.56,"t1":6.32,"reason":"silence","engine":"native","route":"rescore","rescored":true,"rescore_outcome":"used","decode_ms":114.5}"#
    #expect(DictationServerMessage.parse(final) == .final(seq: 1, text: "Can you send me the notes after?", start: 3.56, end: 6.32))

    #expect(DictationServerMessage.parse(#"{"type":"flushed","next_seq":3}"#) == .flushed)
    #expect(DictationServerMessage.parse(#"{"type":"error","error":"sample_rate must be 16000","recoverable":false}"#)
            == .error("sample_rate must be 16000", recoverable: false))
    #expect(DictationServerMessage.parse(#"{"type":"vad","speaking":true}"#) == .other("vad"))
    #expect(DictationServerMessage.parse("not json") == nil)
    #expect(DictationServerMessage.parse(#"{"text":"no type"}"#) == nil)
}

@Test func theStartRequestIsWhatTheServerAccepts() throws {
    let object = try #require(try JSONSerialization.jsonObject(with: Data(DictationServerRequest.start.utf8)) as? [String: Any])
    #expect(object["type"] as? String == "start")
    #expect(object["sample_rate"] as? Int == 16_000)
    #expect(object["channels"] as? Int == 1)
}

/// The order a real two-sentence dictation arrived in, through the transcript as the engine feeds it.
@Test func partialsAndFinalsBuildTheTranscriptAsSpoken() {
    let messages: [DictationServerMessage] = [
        .partial(text: "They're going to", revision: 1, start: 0),
        .partial(text: "They're going to the meeting at noon", revision: 2, start: 0),
        .final(seq: 0, text: "They're going to the meeting at noon.", start: 0, end: 2.58),
        .partial(text: "Can you send me", revision: 1, start: 3.56),
        .partial(text: "Can you send me the notes after", revision: 3, start: 3.56),
        .final(seq: 1, text: "Can you send me the notes after?", start: 3.56, end: 6.32),
        .final(seq: 2, text: "Thanks.", start: 7.36, end: 8.47),
        .flushed,
    ]
    var segments = DictationServerSegments()
    var transcript = DictationTranscript()
    var shown: [String] = []
    for message in messages {
        for update in segments.take(message) {
            transcript.apply(text: update.text, isFinal: update.isFinal)
        }
        shown.append(transcript.live)
    }
    #expect(shown[1] == "They're going to the meeting at noon")
    #expect(shown[3] == "They're going to the meeting at noon. Can you send me")
    #expect(transcript.live == "They're going to the meeting at noon. Can you send me the notes after? Thanks.")
    #expect(transcript.committed == transcript.live)   // everything settled; no guess left over
}

@Test func aPartialRewritesTheWordsBeforeIt() {
    var segments = DictationServerSegments()
    var transcript = DictationTranscript()
    for message: DictationServerMessage in [.partial(text: "I want to meet at 3", revision: 8, start: 0),
                                            .partial(text: "I want to meet at 3:30 tomorrow", revision: 9, start: 0)] {
        for update in segments.take(message) { transcript.apply(text: update.text, isFinal: update.isFinal) }
    }
    #expect(transcript.live == "I want to meet at 3:30 tomorrow")
}

@Test func anOlderGuessArrivingLateIsDropped() {
    var segments = DictationServerSegments()
    #expect(segments.take(.partial(text: "Hello, this is", revision: 2, start: 0)).count == 1)
    #expect(segments.take(.partial(text: "Hell", revision: 1, start: 0)).isEmpty)
    #expect(segments.take(.partial(text: "Hello, this is", revision: 2, start: 0)).isEmpty)
}

/// A segment's rescoring outlasting the pause: the next segment's guess arrives before the final.
@Test func aSlowFinalKeepsTheNextSegmentsGuess() {
    var segments = DictationServerSegments()
    var transcript = DictationTranscript()
    let messages: [DictationServerMessage] = [
        .partial(text: "Their going too the meeting", revision: 1, start: 0),
        .partial(text: "Can you", revision: 1, start: 3.5),
        .final(seq: 0, text: "They're going to the meeting.", start: 0, end: 2.6),
    ]
    for message in messages {
        for update in segments.take(message) { transcript.apply(text: update.text, isFinal: update.isFinal) }
    }
    #expect(transcript.committed == "They're going to the meeting.")
    #expect(transcript.live == "They're going to the meeting. Can you")
    // The first segment's guess, late, doesn't replace the second's.
    #expect(segments.take(.partial(text: "Their going too the meeting at", revision: 2, start: 0)).isEmpty)
}

@Test func aFinalSeenTwiceIsSettledOnce() {
    var segments = DictationServerSegments()
    #expect(segments.take(.final(seq: 4, text: "Thanks.", start: 7, end: 8)).count == 1)
    #expect(segments.take(.final(seq: 4, text: "Thanks.", start: 7, end: 8)).isEmpty)
}

@Test func onlyAWebSocketAddressWithAHostIsAServer() {
    #expect(DictationServerAddress.url(from: "wss://speech.team.example/stream")?.absoluteString
            == "wss://speech.team.example/stream")
    #expect(DictationServerAddress.url(from: "  ws://192.0.2.20:8765/stream \n")?.absoluteString
            == "ws://192.0.2.20:8765/stream")
    #expect(DictationServerAddress.url(from: "WSS://Speech.Example/stream") != nil)
    #expect(DictationServerAddress.url(from: "") == nil)
    #expect(DictationServerAddress.url(from: "https://speech.example/stream") == nil)
    #expect(DictationServerAddress.url(from: "speech.example/stream") == nil)
    #expect(DictationServerAddress.url(from: "wss:///stream") == nil)
}

@Test func theServerAddressIsSavedTrimmed() {
    let store = InMemoryStore()
    let settings = DictationSettingsStore(store: store)
    #expect(settings.load().serverAddress.isEmpty)
    var changed = settings.load()
    changed.serverAddress = "  wss://speech.example/stream \n"
    settings.save(changed)
    #expect(settings.load().serverAddress == "wss://speech.example/stream")
    changed.serverAddress = "   "
    settings.save(changed)
    #expect(settings.load() == DictationSettings())
}

@Test func serverFailuresSayWhatToDo() {
    #expect(DictationFailure.serverUnreachable(.noAddress).detail.contains("Settings"))
    #expect(DictationFailure.serverUnreachable(.certificate).detail.contains("full name"))
    #expect(DictationFailure.serverError("sample_rate must be 16000").detail == "sample_rate must be 16000")
    #expect(DictationFailure.serverUnreachable(.unreachable).symbol == "network.slash")
}

/// Nothing else can recognise the speech, so a server that doesn't answer is said plainly.
@Test func aServerThatDoesNotAnswerIsSaidToBeDown() {
    #expect(DictationFailure.serverUnreachable(.unreachable).title == "The dictation server is down")
    #expect(DictationFailure.serverUnreachable(.unreachable).detail == "Start it, or check its address in Settings")
    #expect(DictationFailure.serverUnreachable(.noAddress).title == "No dictation server set")
}

/// A rescored final whose start is a little earlier than its partials' is still the same segment.
@Test func aFinalWithANudgedStartDoesNotRepeatItsGuess() {
    var segments = DictationServerSegments()
    var transcript = DictationTranscript()
    for message: DictationServerMessage in [.partial(text: "Can you send me the notes", revision: 2, start: 3.60),
                                            .final(seq: 1, text: "Can you send me the notes?", start: 3.56, end: 6.32)] {
        for update in segments.take(message) { transcript.apply(text: update.text, isFinal: update.isFinal) }
    }
    #expect(transcript.live == "Can you send me the notes?")
}

@Test func aGuessForASettledSegmentIsDropped() {
    var segments = DictationServerSegments()
    _ = segments.take(.partial(text: "Thanks", revision: 1, start: 7.36))
    _ = segments.take(.final(seq: 2, text: "Thanks.", start: 7.36, end: 9.19))
    #expect(segments.take(.partial(text: "Thanks a", revision: 2, start: 7.36)).isEmpty)
    // A segment cut at the maximum length runs straight on: the next one starts where it ended.
    #expect(segments.take(.partial(text: "and then", revision: 1, start: 9.19)).count == 1)
}
