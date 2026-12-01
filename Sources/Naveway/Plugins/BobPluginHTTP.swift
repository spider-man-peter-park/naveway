import Foundation

/// A grant authorizes an exact HTTPS destination. Redirects require a new request and grant.
final class BobPluginHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let hosts: Set<String>
    private let protocols: [AnyClass]?
    init(hosts: [String], protocols: [AnyClass]? = nil) {
        self.hosts = Set(hosts)
        self.protocols = protocols
    }

    func request(_ json: String) -> String {
        do {
            guard json.utf8.count <= 12 * 1024 * 1024,
                  let spec = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                throw BobPluginFailure("Invalid or oversized HTTP request.")
            }
            let request = try BobHTTPRequest.make(spec, hosts: hosts)
            let collector = Collector()
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            if let protocols { config.protocolClasses = protocols }
            config.timeoutIntervalForResource = request.timeoutInterval
            let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let task = session.dataTask(with: request)
            task.resume()
            guard collector.done.wait(timeout: .now() + request.timeoutInterval + 0.5) == .success else { throw BobPluginFailure("HTTPS request timed out.") }
            if let failure = collector.error { throw failure }
            guard let response = task.response as? HTTPURLResponse else { throw BobPluginFailure("Missing HTTPS response.") }
            var metadata: [String: Any] = ["url": response.url?.absoluteString ?? "", "statusCode": response.statusCode,
                "expectedContentLength": response.expectedContentLength, "headers": response.allHeaderFields as? [String: String] ?? [:]]
            metadata["MIMEType"] = response.mimeType
            metadata["textEncodingName"] = response.textEncodingName
            metadata["suggestedFilename"] = response.suggestedFilename
            return encode(["base64": collector.data.base64EncodedString(), "response": metadata])
        } catch {
            return encode(["error": ["message": error.localizedDescription, "debugMessage": error.localizedDescription,
                                     "localizedDescription": error.localizedDescription, "code": (error as NSError).code,
                                     "domain": (error as NSError).domain]])
        }
    }

    private func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        var error: Error?

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive bytes: Data) {
            guard data.count + bytes.count <= 6 * 1024 * 1024 else {
                error = BobPluginFailure("The HTTPS response is too large.")
                dataTask.cancel()
                return
            }
            data.append(bytes)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError failure: Error?) {
            if error == nil { error = failure }
            done.signal()
        }
    }
}
