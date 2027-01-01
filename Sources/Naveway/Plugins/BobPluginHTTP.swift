import Foundation

/// A grant authorizes one HTTPS destination. Redirects require a new request.
final class BobPluginHTTP {
    private let hosts: Set<String>
    private let protocols: [AnyClass]?
    private let localModel: BobLocalModelAccess?
    private let serviceProxy: TranslationServiceProxy?
    private let imageTranslation: Bool
    init(hosts: [String], protocols: [AnyClass]? = nil, localModel: BobLocalModelAccess? = nil,
         serviceProxy: TranslationServiceProxy? = nil, imageTranslation: Bool = false) {
        self.hosts = Set(hosts)
        self.protocols = protocols
        self.localModel = localModel
        self.serviceProxy = serviceProxy
        self.imageTranslation = imageTranslation
    }

    func request(_ json: String, cancelled: (() -> Bool)? = nil, onChunk: ((Data, String) -> Bool)? = nil) -> String {
        do {
            guard json.utf8.count <= 12 * 1024 * 1024,
                  let spec = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                throw BobPluginFailure("Invalid or oversized HTTP request.")
            }
            if onChunk != nil, spec["files"] != nil { throw BobPluginFailure("Streaming requests cannot upload multipart files.") }
            if cancelled?() == true { throw URLError(.cancelled) }
            let request = try BobHTTPRequest.make(spec, hosts: hosts, localModel: localModel)
            // Some local servers label event streams as plain text. If the
            // caller specifically requested SSE, never discard corrupt bytes.
            let expectsEvents = request.value(forHTTPHeaderField: "Accept")?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "text/event-stream"
            let collector = Collector(limit: (imageTranslation && onChunk == nil ? 10 : 6) * 1024 * 1024)
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            if localModel != nil {
                config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                                    "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
            } else {
                serviceProxy?.apply(to: config)
            }
            if let protocols { config.protocolClasses = protocols }
            config.timeoutIntervalForResource = request.timeoutInterval
            let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let task = session.dataTask(with: request)
            task.resume()
            let deadline = Date(timeIntervalSinceNow: request.timeoutInterval + 0.5)
            var body = Data()
            var decoder = StreamText()
            while let chunks = try collector.next(until: deadline, polling:cancelled != nil) {
                if cancelled?() == true { throw URLError(.cancelled) }
                for bytes in chunks {
                    if let onChunk {
                        // JS callbacks run on the evaluating thread, never the URLSession delegate queue.
                        let text = decoder.consume(bytes)
                        if text == nil && (expectsEvents || task.response?.mimeType?.lowercased() == "text/event-stream") {
                            throw StreamText.invalidEncoding
                        }
                        guard onChunk(bytes, text ?? "") else { throw CancellationError() }
                        if cancelled?() == true { throw URLError(.cancelled) }
                    } else { body.append(bytes) }
                }
            }
            if cancelled?() == true { throw URLError(.cancelled) }
            guard let response = task.response as? HTTPURLResponse else { throw BobPluginFailure("Missing HTTPS response.") }
            if expectsEvents || response.mimeType?.lowercased() == "text/event-stream", !decoder.isComplete {
                throw StreamText.invalidEncoding
            }
            var metadata: [String: Any] = ["url": response.url?.absoluteString ?? "", "statusCode": response.statusCode,
                "expectedContentLength": response.expectedContentLength, "headers": response.allHeaderFields as? [String: String] ?? [:]]
            metadata["MIMEType"] = response.mimeType
            metadata["textEncodingName"] = response.textEncodingName
            metadata["suggestedFilename"] = response.suggestedFilename
            var result: [String: Any] = ["response": metadata]
            if onChunk == nil {
                // Image translation carries the encoded raster inside JSON.
                if imageTranslation, let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    result["data"] = payload
                } else {
                    guard body.count <= 6 * 1024 * 1024 else { throw BobPluginFailure("The HTTPS response is too large.") }
                    result["base64"] = body.base64EncodedString()
                }
            }
            return encode(result)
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

    private struct StreamText {
        static let invalidEncoding = BobPluginFailure("The service returned an invalid UTF-8 event stream.")
        // A UTF-8 scalar can straddle two URLSession callbacks.
        private var tail = Data()
        var isComplete: Bool { tail.isEmpty }
        mutating func consume(_ bytes: Data) -> String? {
            var combined = tail
            combined.append(bytes)
            tail.removeAll(keepingCapacity: true)
            for count in 1...min(3, combined.count) {
                let end = combined.suffix(count)
                let lead = end[end.startIndex]
                let width: Int
                switch lead {
                case 0xC2...0xDF: width = 2
                case 0xE0...0xEF: width = 3
                case 0xF0...0xF4: width = 4
                default: continue
                }
                if count < width, end.dropFirst().allSatisfy({ (0x80...0xBF).contains($0) }) {
                    tail = Data(end)
                    combined.removeLast(count)
                    break
                }
            }
            // Binary plugins still get every raw byte. An event stream must
            // never silently skip a corrupt delta and then report success.
            return String(data: combined, encoding: .utf8)
        }
    }

    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let condition = NSCondition()
        private var chunks = [Data]()
        private var received = 0
        private var finished = false
        private var error: Error?

        init(limit: Int) { self.limit = limit }

        func next(until deadline: Date, polling: Bool) throws -> [Data]? {
            condition.lock()
            defer { condition.unlock() }
            while chunks.isEmpty && !finished && error == nil {
                let wake = polling ? min(deadline,Date(timeIntervalSinceNow:0.015)) : deadline
                if !condition.wait(until:wake) {
                    if Date() >= deadline { throw BobPluginFailure("HTTPS request timed out.") }
                    return []
                }
            }
            if let error { throw error }
            if chunks.isEmpty { return nil }
            let ready = chunks
            chunks = []
            return ready
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive bytes: Data) {
            guard !bytes.isEmpty else { return }
            condition.lock()
            defer { condition.signal(); condition.unlock() }
            guard received + bytes.count <= limit else {
                error = BobPluginFailure("The HTTPS response is too large.")
                dataTask.cancel()
                return
            }
            received += bytes.count
            if chunks.count >= 32 { chunks[chunks.count - 1].append(bytes) }
            else { chunks.append(bytes) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError failure: Error?) {
            condition.lock()
            if error == nil { error = failure }
            finished = true
            condition.signal()
            condition.unlock()
        }
    }
}
