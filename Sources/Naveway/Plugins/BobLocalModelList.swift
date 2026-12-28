import Foundation

enum BobLocalModelList {
    private static let unavailable = "The local model server could not list its models."

    static func names(from data: Data, server: BobLocalModelServer) throws -> [String] {
        let ollama = server == .ollama
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object[ollama ? "models" : "data"] as? [[String: Any]] else {
            throw BobPluginFailure(ollama ? "Ollama returned an invalid model list." : "LM Studio returned an invalid model list.")
        }
        var seen: Set<String> = []
        return models.compactMap { model in
            guard let name = model[ollama ? "name" : "id"] as? String,
                  !name.isEmpty, name.count <= 128, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            if ollama {
                let leaf = name.split(separator: "/").last?.lowercased() ?? ""
                func localField(_ key: String) -> Bool {
                    model[key] == nil || model[key] is NSNull || model[key] as? String == ""
                }
                guard !leaf.isEmpty, localField("remote_host"), localField("remote_model"),
                      leaf.range(of: #"(?:^|:)cloud$|-cloud(?::|$)"#, options: .regularExpression) == nil else { return nil }
            }
            return seen.insert(name).inserted ? name : nil
        }
    }

    static func load(_ job: BobJob, expected: BobLocalModelAccess, catalog: BobLocalModelCatalog = .bundled,
                     protocols: [AnyClass]? = nil) async throws -> [String] {
        guard job.service.enabled, let access = try catalog.access(for: job.service),
              access.server == expected.server, access.port == expected.port else {
            throw BobPluginFailure("The selected plugin changed. Reload the available services.")
        }
        var headers: [String: String] = [:]
        if access.server == .lmStudio, let token = job.sessionOptions["key"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty { headers["Authorization"] = "Bearer " + token }
        let path = access.server == .ollama ? "/api/tags" : "/v1/models"
        let spec: [String: Any] = ["method": "GET", "timeout": 10, "header": headers,
                                   "url": "http://\(BobLocalModelAccess.host):\(access.port)\(path)"]
        let request = String(decoding: try JSONSerialization.data(withJSONObject: spec), as: UTF8.self)
        try Task.checkCancellation()
        let worker = Task.detached {
            let http = BobPluginHTTP(hosts: [], protocols: protocols, localModel: access)
            let raw = http.request(request, cancelled: { Task.isCancelled })
            try Task.checkCancellation()
            guard let reply = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                throw BobPluginFailure(unavailable)
            }
            if let error = reply["error"] as? [String: Any], error["code"] as? Int == NSURLErrorCannotConnectToHost {
                throw BobPluginFailure("Start the local model server and check its port in the service settings.")
            }
            let status = (reply["response"] as? [String: Any])?["statusCode"] as? Int ?? 0
            if status == 401 || status == 403 { throw BobPluginFailure("The local model server rejected the API token.") }
            guard (200..<300).contains(status), let bytes = reply["base64"] as? String, let data = Data(base64Encoded: bytes) else {
                throw BobPluginFailure(unavailable)
            }
            return try names(from: data, server: access.server)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
}
