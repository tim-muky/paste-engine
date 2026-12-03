import os

/// Unified logging. NEVER log clipboard or prompt content, keys, or anything derived from them —
/// only counts, kinds, durations and error codes.
enum Log {
    static let app = Logger(subsystem: AppEnvironment.bundleIdentifier, category: "app")
    static let vault = Logger(subsystem: AppEnvironment.bundleIdentifier, category: "vault")
    static let clipboard = Logger(subsystem: AppEnvironment.bundleIdentifier, category: "clipboard")
    static let prompts = Logger(subsystem: AppEnvironment.bundleIdentifier, category: "prompts")
    static let ui = Logger(subsystem: AppEnvironment.bundleIdentifier, category: "ui")
}
