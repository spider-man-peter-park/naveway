import Darwin
import Foundation
import JavaScriptCore

struct BobJob: Codable {
    let service: BobService
    let inspect: Bool
    var text = ""
    var from = "auto"
    var to = "en"
    var detectFrom = "en"
    var image: Data?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var sessionOptions: [String: String] = [:]
}

struct BobReply: Codable {
    var languages: [String]?
    var text: String?
    var audio: Data?
    var error: String?
    var sourceLanguage: String?
    var targetLanguage: String?
}

enum BobPluginRunner {
    static func invoke(_ job: BobJob, timeout: TimeInterval = 60, executable: URL? = Bundle.main.executableURL) async throws -> BobReply {
        guard job.inspect || job.service.enabled else { throw BobPluginFailure("Enable this plugin before running it.") }
        guard let executable else { throw BobPluginFailure("Cannot find the Naveway plugin worker.") }
        let work = Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = folder.appendingPathComponent("request")
            let output = folder.appendingPathComponent("response")
            try JSONEncoder().encode(job).write(to: input)
            guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let inputHandle = try FileHandle(forReadingFrom: input)
            let outputHandle = try FileHandle(forWritingTo: output)
            defer { try? inputHandle.close(); try? outputHandle.close() }
            let worker = Process()
            worker.executableURL = executable
            worker.arguments = ["--bob-plugin-worker"]
            worker.environment = [:]
            worker.standardInput = inputHandle
            worker.standardOutput = outputHandle
            worker.standardError = FileHandle.nullDevice
            try Task.checkCancellation()
            try worker.run()
            defer {
                if worker.isRunning { kill(worker.processIdentifier, SIGKILL) }
                worker.waitUntilExit()
            }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(timeout)
            while worker.isRunning {
                try Task.checkCancellation()
                guard clock.now < deadline else { throw BobPluginFailure("Plugin timed out.") }
                try await Task.sleep(for: .milliseconds(25))
            }
            let values = try output.resourceValues(forKeys: [.fileSizeKey])
            guard worker.terminationStatus == 0, (values.fileSize ?? 0) < 16 * 1024 * 1024,
                  let result = try? JSONDecoder().decode(BobReply.self, from: Data(contentsOf: output)) else {
                throw BobPluginFailure("The plugin worker stopped without returning a valid response.")
            }
            if let error = result.error { throw BobPluginFailure(error) }
            return result
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}

enum BobPluginWorker {
    static func run() {
        let result: BobReply
        do {
            let input = FileHandle.standardInput
            var bytes = Data()
            while let chunk = try input.read(upToCount: 65_536), !chunk.isEmpty {
                guard bytes.count + chunk.count <= 24 * 1024 * 1024 else { throw BobPluginFailure("Plugin request is too large.") }
                bytes.append(chunk)
            }
            let job = try JSONDecoder().decode(BobJob.self, from: bytes)
            result = try evaluate(job)
        } catch { result = BobReply(error: error.localizedDescription) }
        if let json = try? JSONEncoder().encode(result) { FileHandle.standardOutput.write(json) }
    }

    private static func evaluate(_ job: BobJob) throws -> BobReply {
        guard let context = JSContext() else { throw BobPluginFailure("JavaScriptCore is unavailable.") }
        var finished: BobReply?
        var exception: String?
        context.exceptionHandler = { _, value in exception = value?.toString() ?? "JavaScript error." }
        let config = try JSONEncoder().encode(job)
        context.setObject(String(decoding: config, as: UTF8.self), forKeyedSubscript: "__bobInput" as NSString)
        let done: @convention(block) (String) -> Void = { json in
            guard finished == nil else { return }
            guard json.utf8.count <= 12 * 1024 * 1024, let reply = try? JSONDecoder().decode(BobReply.self, from: Data(json.utf8)) else {
                finished = BobReply(error: "The plugin returned an invalid or oversized result.")
                return
            }
            finished = reply
        }
        let http = BobPluginHTTP(hosts: job.inspect ? [] : job.service.hosts)
        let send: @convention(block) (String) -> String = { http.request($0) }
        let encode: @convention(block) (String) -> String = { Data($0.utf8).base64EncodedString() }
        let decode: @convention(block) (String) -> String? = {
            guard let data = Data(base64Encoded: $0) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        context.setObject(done, forKeyedSubscript: "__bobDone" as NSString)
        context.setObject(send, forKeyedSubscript: "__bobHTTP" as NSString)
        context.setObject(encode, forKeyedSubscript: "__bobEncode" as NSString)
        context.setObject(decode, forKeyedSubscript: "__bobDecode" as NSString)
        context.evaluateScript(BobPluginBridge.source)
        while finished == nil && exception == nil {
            // Async JS functions schedule Promise continuations on this context's run loop.
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        if let exception { throw BobPluginFailure(String(exception.prefix(800))) }
        guard let finished else { throw BobPluginFailure("The plugin did not finish.") }
        return finished
    }
}
