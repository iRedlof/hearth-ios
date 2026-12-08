import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// Limits of `cpNoRedirectTransport`.
public enum CpNoRedirect {
    /// The whole call (connect, send, wait, read) must finish within this many seconds. Enforced in
    /// Swift on every platform: swift-corelibs-foundation ignores `timeoutIntervalForResource`.
    public static let resourceTimeout: TimeInterval = 30
    /// A reply body larger than this is refused (`CpNoRedirectTransportError.replyTooLarge`).
    public static let maxReplyBytes = 1_048_576
}

public enum CpNoRedirectTransportError: Error, Sendable, Equatable {
    case replyTooLarge
}

/// The real transport for the password sign-in: one ephemeral URLSession per call, with no cookie
/// storage, credential storage or cache, that NEVER follows a redirect. A 3xx comes back as the
/// reply itself (and `cpPasswordSignIn` turns it into `.failed`), so the password body and cookies
/// go only to the URL they were addressed to.
///
/// How redirects are refused: the task is a delegate-driven data task (no completion handler) and
/// the session delegate's `willPerformHTTPRedirection` answers `nil`. Darwin Foundation and
/// swift-corelibs-foundation (Linux, which consults `task.delegate`, falling back to the session
/// delegate) both treat `nil` as "deliver the redirect response as final". Proven over a loopback
/// socket on both platforms by `CpNoRedirectTransportTests`.
///
/// Limits, identical on Darwin and Linux:
/// - Overall deadline `CpNoRedirect.resourceTimeout`: a Swift sleeper task fails the call with
///   `URLError(.timedOut)` and cancels the URLSession task when it elapses. This is the authority;
///   URLSession's own `timeoutIntervalForResource` is a no-op on Linux, where only an idle timer
///   (`request.timeoutInterval`, reset by every byte) exists, so a trickling server could otherwise
///   hold the call open forever.
/// - Idle timeout `request.timeoutInterval` (URLSession's per-request timer).
/// - Reply bodies over `CpNoRedirect.maxReplyBytes` are refused.
/// - Cancelling the Swift task returns at once (throwing `CancellationError`), whatever URLSession
///   does afterwards.
public let cpNoRedirectTransport: CpClient.Transport = cpNoRedirectTransport(deadline: CpNoRedirect.resourceTimeout)

/// The same transport with another overall deadline (tests use a short one).
func cpNoRedirectTransport(deadline: TimeInterval) -> CpClient.Transport {
    { request in try await CpNoRedirectCall().run(request, deadline: deadline) }
}

private final class CpNoRedirectCall: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let outcome = CpOneShot<(Data, HTTPURLResponse)>()
    // `body` is guarded by `lock`; URLSession calls the delegate on its own queue.
    private let lock = NSLock()
    private var body = Data()

    func run(_ request: URLRequest, deadline: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = max(request.timeoutInterval, 1)
        // The session retains its delegate (self) until invalidated, which `defer` does once the call ends.
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        let outcome = self.outcome
        let nanoseconds = UInt64(max(deadline, 0) * 1_000_000_000)
        let sleeper = Task {
            try await Task.sleep(nanoseconds: nanoseconds)
            outcome.complete(.failure(URLError(.timedOut)))
            task.cancel()
        }
        defer { sleeper.cancel() }
        return try await withTaskCancellationHandler {
            task.resume()
            return try await outcome.wait()
        } onCancel: {
            // Resolve the call now: a cancelled URLSession task may report late, or (cancelled
            // before it started) never.
            outcome.complete(.failure(CancellationError()))
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let fits = body.count + data.count <= CpNoRedirect.maxReplyBytes
        if fits { body.append(data) }
        lock.unlock()
        if !fits {
            outcome.complete(.failure(CpNoRedirectTransportError.replyTooLarge))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let received = body
        lock.unlock()
        if let error {
            outcome.complete(.failure(error))
        } else if let response = task.response as? HTTPURLResponse {
            outcome.complete(.success((received, response)))
        } else {
            outcome.complete(.failure(URLError(.badServerResponse)))
        }
    }
}

/// A result delivered exactly once to a single waiter. Whichever comes first (completion or
/// `wait`), the waiter is resumed once; later completions are ignored.
final class CpOneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var waiter: CheckedContinuation<Value, Error>?
    private var completed = false

    func complete(_ outcome: Result<Value, Error>) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        let pending = waiter
        waiter = nil
        if pending == nil { result = outcome }
        lock.unlock()
        pending?.resume(with: outcome)
    }

    /// Wait for the result. Call at most once.
    func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let ready = result {
                result = nil
                lock.unlock()
                continuation.resume(with: ready)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }
}
