import Foundation
import Testing
@testable import GlobeDictateCore

@Test func codecRoundTrip() throws {
    let request = TranscribeRequest(id: 3, wav: "/t/a b.wav")
    let data = TranscriberCodec.encode(request)
    #expect(String(decoding: data, as: UTF8.self).filter { $0 == "\n" }.count == 1)
    #expect(data.last == UInt8(ascii: "\n"))
    #expect(try JSONDecoder().decode(TranscribeRequest.self, from: data) == request)

    let response = TranscriberCodec.decode(line: #"{"id":3,"text":"selam","lang":"tr","ms":900}"#)
    #expect(response?.id == 3)
    #expect(response?.text == "selam")
    #expect(response?.lang == "tr")
    #expect(response?.ms == 900)
    #expect(TranscriberCodec.decode(line: #"{"ready":true}"#)?.ready == true)
    #expect(TranscriberCodec.decode(line: #"{"id":4,"error":"boom"}"#)?.error == "boom")
    #expect(TranscriberCodec.decode(line: "garbage") == nil)
    #expect(TranscriberCodec.decode(line: "") == nil)
}

@Test func requestForAFinalTextIsTheSameAsBefore() throws {
    let final = TranscriberCodec.encode(TranscribeRequest(id: 1, wav: "a"))
    #expect(try JSONDecoder().decode([String: AnyValue].self, from: final).keys.sorted() == ["id", "wav"])
    let partial = TranscriberCodec.encode(TranscribeRequest(id: 1, wav: "a", isPartial: true, language: "tr"))
    #expect(try JSONDecoder().decode([String: AnyValue].self, from: partial).keys.sorted()
        == ["id", "lang", "partial", "wav"])
}

private struct AnyValue: Decodable {
    init(from decoder: Decoder) throws {}
}

@Test func encodedPathStaysOnOneLine() throws {
    let request = TranscribeRequest(id: 1, wav: "/t/ses \"ğ\"\n.wav")
    let data = TranscriberCodec.encode(request)
    #expect(data.filter { $0 == UInt8(ascii: "\n") }.count == 1)
    #expect(try JSONDecoder().decode(TranscribeRequest.self, from: data) == request)
}

@Test func decodeToleratesTrailingNewlineAndUnknownKeys() {
    let response = TranscriberCodec.decode(line: "{\"id\":1,\"text\":\"ğüş\",\"extra\":[1]}\r\n")
    #expect(response?.text == "ğüş")
}

@Test func unusualTimingNeverVoidsTheTranscript() {
    let cases: [(ms: String, expected: Int?)] = [
        ("900", 900), ("900.5", 901), ("900.4", 900), (#""fast""#, nil), ("null", nil), ("1e300", nil),
    ]
    for (ms, expected) in cases {
        let response = TranscriberCodec.decode(line: #"{"id":1,"text":"a","ms":\#(ms)}"#)
        #expect(response?.id == 1)
        #expect(response?.text == "a")
        #expect(response?.ms == expected)
    }
}

@Test func settledTextIsReadAndMayBeMissing() {
    let cases: [(field: String, expected: String?)] = [
        (#","settled":"Bir iki.""#, "Bir iki."), (#","settled":"""#, ""), (#","settled":null"#, nil), ("", nil),
        (#","settled":5"#, nil),
    ]
    for (field, expected) in cases {
        let response = TranscriberCodec.decode(line: #"{"id":1,"text":"","end":320000\#(field)}"#)
        #expect(response?.end == 320_000)
        #expect(response?.settled == expected)
    }
}
