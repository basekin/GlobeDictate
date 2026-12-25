import os

/// Unified log, subsystem `local.globedictate`. Transcript text must never be logged.
enum Log {
    static let app = Logger(subsystem: "local.globedictate", category: "app")
    static let hotkey = Logger(subsystem: "local.globedictate", category: "hotkey")
    static let audio = Logger(subsystem: "local.globedictate", category: "audio")
    static let sidecar = Logger(subsystem: "local.globedictate", category: "sidecar")
    static let insert = Logger(subsystem: "local.globedictate", category: "insert")
}
