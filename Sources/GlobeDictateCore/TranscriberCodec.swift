import Foundation

public struct TranscribeRequest: Codable, Equatable, Sendable {
    public let id: Int
    public let wav: String
    /// A quick guess at a recording that is still going on. nil means a final text.
    public let partial: Bool?
    /// The language of what came before.
    public let lang: String?
    /// Neither a guess nor a final text: the audio from this position on, to work ahead for the final one.
    public let prepare: Int?

    public init(id: Int, wav: String, isPartial: Bool = false, language: String? = nil, prepareFrom position: Int? = nil) {
        self.id = id
        self.wav = wav
        partial = isPartial ? true : nil
        lang = language
        prepare = position
    }
}

public struct TranscribeResponse: Codable, Equatable, Sendable {
    public var id: Int?
    public var text: String?
    public var lang: String?
    /// The language was heard clearly.
    public var clear: Bool?
    /// Up to where the final text is prepared.
    public var end: Int?
    /// The final text of everything before `end`; nil if it is not certain yet.
    public var settled: String?
    public var ms: Int?
    public var ready: Bool?
    public var error: String?
}

extension TranscribeResponse {
    /// `ms` is informational, so an odd value must not void the transcript: it is rounded, or nil.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        lang = try c.decodeIfPresent(String.self, forKey: .lang)
        clear = try c.decodeIfPresent(Bool.self, forKey: .clear)
        end = try c.decodeIfPresent(Int.self, forKey: .end)
        // Without it only the correction while speaking is missing, so it must not void the rest.
        settled = try? c.decode(String.self, forKey: .settled)
        ms = (try? c.decode(Double.self, forKey: .ms)).flatMap { Int(exactly: $0.rounded()) }
        ready = try c.decodeIfPresent(Bool.self, forKey: .ready)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// One JSON object per line, exchanged with the Python sidecar over stdin/stdout.
public enum TranscriberCodec {
    public static func encode(_ r: TranscribeRequest) -> Data {
        // Encoding numbers and strings cannot fail; JSON escapes newlines inside the path.
        var data = try! JSONEncoder().encode(r)
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// Nil when the line is not a JSON object of the expected shape.
    public static func decode(line: String) -> TranscribeResponse? {
        try? JSONDecoder().decode(TranscribeResponse.self, from: Data(line.utf8))
    }
}
