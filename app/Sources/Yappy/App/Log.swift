import os

/// Yappy's unified-log channels. Read them with
///   log stream --level debug --predicate 'subsystem == "dev.yappy.app"'
/// Never logs what was said: only events, devices, formats, timings and errors.
enum Log {
    static let audio = Logger(subsystem: "dev.yappy.app", category: "audio")
    static let dictation = Logger(subsystem: "dev.yappy.app", category: "dictation")
    static let dive = Logger(subsystem: "dev.yappy.app", category: "dive")
    static let app = Logger(subsystem: "dev.yappy.app", category: "app")
}
