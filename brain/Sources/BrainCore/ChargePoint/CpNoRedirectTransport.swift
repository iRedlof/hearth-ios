import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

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
public let cpNoRedirectTransport: CpClient.Transport = { request in
    try await CpNoRedirectCall().run(request)
}

private final class CpNoRedirectCall: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // All mutable state is guarded by `lock`; URLSession calls the delegate on its own queue.
    private let lock = NSLock()
    private var body = Data()
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?

    func run(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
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
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                lock.lock(); continuation = waiter; lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); body.append(data); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let waiter = continuation
        continuation = nil
        let received = body
        lock.unlock()
        if let error {
            waiter?.resume(throwing: error)
        } else if let response = task.response as? HTTPURLResponse {
            waiter?.resume(returning: (received, response))
        } else {
            waiter?.resume(throwing: URLError(.badServerResponse))
        }
    }
}
