import Foundation

/// A grant authorizes one HTTPS destination. Redirects require a new request.
final class BobPluginHTTP {
    private let hosts: Set<String>
    private let protocols: [AnyClass]?
    init(hosts: [String], protocols: [AnyClass]? = nil) {
        self.hosts = Set(hosts)
        self.protocols = protocols
    }

    func request(_ json: String, cancelled: (() -> Bool)? = nil, onChunk: ((Data, String) -> Bool)? = nil) -> String {
        do {
            guard json.utf8.count <= 12 * 1024 * 1024,
                  let spec = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                throw BobPluginFailure("Invalid or oversized HTTP request.")
            }
            if onChunk != nil, spec["files"] != nil { throw BobPluginFailure("Streaming requests cannot upload multipart files.") }
            if cancelled?() == true { throw URLError(.cancelled) }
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
            let deadline = Date(timeIntervalSinceNow: request.timeoutInterval + 0.5)
            var body = Data()
            var decoder = StreamText()
            while let chunks = try collector.next(until: deadline, polling:cancelled != nil) {
                if cancelled?() == true { throw URLError(.cancelled) }
                for bytes in chunks {
                    if let onChunk {
                        // JS callbacks run on the evaluating thread, never the URLSession delegate queue.
                        guard onChunk(bytes, decoder.consume(bytes)) else { throw CancellationError() }
                    } else { body.append(bytes) }
                }
            }
            guard let response = task.response as? HTTPURLResponse else { throw BobPluginFailure("Missing HTTPS response.") }
            var metadata: [String: Any] = ["url": response.url?.absoluteString ?? "", "statusCode": response.statusCode,
                "expectedContentLength": response.expectedContentLength, "headers": response.allHeaderFields as? [String: String] ?? [:]]
            metadata["MIMEType"] = response.mimeType
            metadata["textEncodingName"] = response.textEncodingName
            metadata["suggestedFilename"] = response.suggestedFilename
            var result: [String: Any] = ["response": metadata]
            if onChunk == nil { result["base64"] = body.base64EncodedString() }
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
        // A UTF-8 scalar can straddle two URLSession callbacks.
        private var tail = Data()
        mutating func consume(_ bytes: Data) -> String {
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
            return String(data: combined, encoding: .utf8) ?? ""
        }
    }

    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let condition = NSCondition()
        private var chunks = [Data]()
        private var received = 0
        private var finished = false
        private var error: Error?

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
            guard received + bytes.count <= 6 * 1024 * 1024 else {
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
