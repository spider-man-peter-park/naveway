import Foundation

/// A grant authorizes an exact HTTPS destination. Redirects require a new request and grant.
final class BobPluginHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let hosts: Set<String>
    init(hosts: [String]) { self.hosts = Set(hosts) }

    func request(_ json: String) -> String {
        do {
            guard let spec = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let address = spec["url"] as? String, let url = URL(string: address),
                  url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), hosts.contains(host),
                  url.user == nil, url.password == nil, url.port == nil || url.port == 443 else {
                throw BobPluginFailure("This plugin has no HTTPS permission for that destination.")
            }
            let method = (spec["method"] as? String ?? "GET").uppercased()
            guard ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"].contains(method) else { throw BobPluginFailure("Unsupported HTTP method.") }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.httpMethod = method
            for (key, value) in spec["header"] as? [String: String] ?? [:] {
                guard !["host", "cookie", "proxy-authorization", "connection", "content-length"].contains(key.lowercased()) else { continue }
                request.setValue(value, forHTTPHeaderField: key)
            }
            if let raw = spec["bodyBase64"] as? String {
                if let data = Data(base64Encoded: raw) { request.httpBody = data }
                else { throw BobPluginFailure("Invalid binary request body.") }
            } else if let body = spec["body"], !(body is NSNull) {
                if let string = body as? String { request.httpBody = Data(string.utf8) }
                else if let fields = body as? [String: Any],
                        (request.value(forHTTPHeaderField: "Content-Type") ?? "application/x-www-form-urlencoded").lowercased().hasPrefix("application/x-www-form-urlencoded") {
                    if request.value(forHTTPHeaderField: "Content-Type") == nil {
                        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    }
                    var parts = URLComponents()
                    parts.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: String(describing: $0.value)) }
                    request.httpBody = Data((parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
                } else {
                    request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
                    if request.value(forHTTPHeaderField: "Content-Type") == nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
                }
            }
            let collector = Collector()
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForResource = 25
            let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let task = session.dataTask(with: request)
            task.resume()
            guard collector.done.wait(timeout: .now() + 26) == .success else { throw BobPluginFailure("HTTPS request timed out.") }
            if let failure = collector.error { throw failure }
            guard let response = task.response as? HTTPURLResponse else { throw BobPluginFailure("Missing HTTPS response.") }
            return encode(["base64": collector.data.base64EncodedString(), "response": ["url": url.absoluteString, "statusCode": response.statusCode,
                                                                                         "headers": response.allHeaderFields as? [String: String] ?? [:]]])
        } catch { return encode(["error": ["message": error.localizedDescription]]) }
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
