import Foundation

/// How long a confirmed command's failed re-read is retried by the brain (0.3.14), and how long the
/// phone's confirm step waits on it (`readingAfter`) before it gives way: one cap for both.
public let CP_REREAD_RETRY_SECONDS: TimeInterval = 60
