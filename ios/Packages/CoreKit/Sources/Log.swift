import os

/// Central logging facade over `os.Logger` so every module logs under one
/// subsystem (the structured-logging counterpart of the backend's zerolog).
public enum Log {
    public static let subsystem = "com.munch.pos"

    /// Example: `Log.logger(category: "auth").info("login succeeded")`
    public static func logger(category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }
}
