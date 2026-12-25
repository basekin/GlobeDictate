import Foundation

/// How to use the answer to a request for a file of which the first `have` bytes are on disk.
public enum ResumedDownload: Equatable, Sendable {
    /// Write the body at this offset and drop whatever was there.
    case write(at: Int64)
    /// The part on disk is of no use to this server; delete it and ask for the whole file.
    case startOver
    case refused(status: Int)
    /// Something else than our file, for example the login page of a hotel network. The part stays.
    case notOurFile

    /// `contentLength` is nil if the server did not say.
    public init(status: Int, contentRange: String?, contentLength: Int64?, have: Int64, size: Int64) {
        switch status {
        case 200 where contentLength.map({ $0 != size }) == true:
            self = .notOurFile
        case 200:
            // The server ignored the range and sends everything.
            self = .write(at: 0)
        case 206 where contentRange == "bytes \(have)-\(size - 1)/\(size)":
            self = .write(at: have)
        case 206, 416:
            self = have > 0 ? .startOver : .refused(status: status)
        default:
            self = .refused(status: status)
        }
    }

    /// The value of the Range header; nil for the whole file.
    public static func range(have: Int64) -> String? {
        have > 0 ? "bytes=\(have)-" : nil
    }
}

public enum DiskSpace {
    /// Room that stays free for the rest of the system.
    public static let reserve: Int64 = 500_000_000

    /// How many bytes the user has to free before `needed` more can be written; 0 if none.
    public static func shortage(needed: Int64, available: Int64) -> Int64 {
        max(0, needed + reserve - available)
    }
}
