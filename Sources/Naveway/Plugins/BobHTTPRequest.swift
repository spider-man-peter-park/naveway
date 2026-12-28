import Foundation

enum BobHTTPRequest {
    static func make(_ spec: [String: Any], hosts: Set<String>, localModel: BobLocalModelAccess? = nil) throws -> URLRequest {
        let method = (spec["method"] as? String ?? "GET").uppercased()
        let url = try localModel?.destination(spec["url"], method: method) ?? destination(spec["url"], scheme: "https", hosts: hosts)
        guard ["GET","HEAD","POST","PUT","PATCH","DELETE"].contains(method) else { throw BobPluginFailure("Unsupported HTTP method.") }
        let seconds = (spec["timeout"] as? NSNumber)?.doubleValue ?? 20
        guard seconds.isFinite, seconds > 0 else { throw BobPluginFailure("Invalid request timeout.") }
        var request = URLRequest(url: url, timeoutInterval: min(30, max(0.05, seconds)))
        request.httpMethod = method
        try setHeaders(spec["header"] as? [String:String] ?? [:],on:&request)
        let fields = spec["body"] as? [String: Any]
        if let parts = spec["files"] as? [[String: String]], !parts.isEmpty {
            guard !["GET","HEAD"].contains(method), parts.count <= 16 else { throw BobPluginFailure("Invalid multipart request.") }
            let boundary = "Naveway-" + UUID().uuidString
            request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            var data = Data()
            func add(_ text: String) { data.append(Data(text.utf8)) }
            func quoted(_ field: String) -> Bool { !field.isEmpty && safe(field) && !field.contains("\"") && !field.contains("\\") }
            for (key,value) in (fields ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard quoted(key) else { throw BobPluginFailure("Invalid form field name.") }
                add("--" + boundary + "\r\nContent-Disposition: form-data; name=\"" + key + "\"\r\n\r\n" + String(describing: value) + "\r\n")
            }
            for part in parts {
                guard let key = part["name"], quoted(key), let filename = part["filename"], quoted(filename),
                      let raw = part["data"], let bytes = Data(base64Encoded: raw), data.count + bytes.count <= 8 * 1024 * 1024 else {
                    throw BobPluginFailure("Invalid or oversized multipart file.")
                }
                let type = part["content-type"] ?? "application/octet-stream"
                guard safe(type) else { throw BobPluginFailure("Invalid file content type.") }
                add("--" + boundary + "\r\nContent-Disposition: form-data; name=\"" + key + "\"; filename=\"" + filename + "\"\r\nContent-Type: " + type + "\r\n\r\n")
                data.append(bytes); add("\r\n")
            }
            add("--" + boundary + "--\r\n")
            request.httpBody = data
        } else if ["GET","HEAD","DELETE"].contains(method), let fields {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let encoded = form(fields)
            let existing = parts?.percentEncodedQuery ?? ""
            parts?.percentEncodedQuery = [existing,encoded].filter { !$0.isEmpty }.joined(separator: "&")
            guard let url = parts?.url else { throw BobPluginFailure("Invalid HTTP query.") }
            request.url = url
        } else if let raw = spec["bodyBase64"] as? String {
            guard let bytes = Data(base64Encoded: raw) else { throw BobPluginFailure("Invalid binary body.") }
            request.httpBody = bytes
        } else if let body = spec["body"], !(body is NSNull) {
            let type = request.value(forHTTPHeaderField: "Content-Type")?.lowercased()
            if let string = body as? String { request.httpBody = Data(string.utf8) }
            else if let fields, (type ?? "application/x-www-form-urlencoded").hasPrefix("application/x-www-form-urlencoded") {
                if type == nil { request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type") }
                request.httpBody = Data(form(fields).utf8)
            } else {
                if type == nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
                request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
            }
        }
        if let localModel { _ = try localModel.destination(request.url?.absoluteString, method: method) }
        guard (request.httpBody?.count ?? 0) <= 8 * 1024 * 1024 else { throw BobPluginFailure("The request body exceeds 8 MB.") }
        return request
    }

    static func destination(_ address: Any?, scheme: String, hosts: Set<String>) throws -> URL {
        guard let address = address as? String, let url = URL(string: address),
              url.scheme?.lowercased() == scheme, let host = url.host?.lowercased(), hosts.contains(host),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else {
            throw BobPluginFailure("This plugin has no " + scheme.uppercased() + " permission for that destination.")
        }
        return url
    }

    static func setHeaders(_ headers: [String:String], on request: inout URLRequest) throws {
        for (key, value) in headers {
            guard !["host","cookie","proxy-authorization","connection","content-length"].contains(key.lowercased()) else { continue }
            guard key.range(of: #"^[!#$%&'*+.^_`|~A-Za-z0-9-]+$"#, options: .regularExpression) != nil, safe(value) else {
                throw BobPluginFailure("Invalid HTTP header.")
            }
            request.setValue(value, forHTTPHeaderField: key)
        }
    }

    private static func safe(_ string: String) -> Bool {
        !string.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func form(_ fields: [String: Any]) -> String {
        var parts = URLComponents()
        parts.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: String(describing: $0.value)) }
        return (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }
}
