import BobPluginBuiltins
import Darwin
import Security
import Foundation
import JavaScriptCore

struct BobJob: Codable {
    let service: BobService
    let inspect: Bool
    var validate: Bool?
    var text = ""
    var from = "auto"
    var to = "en"
    var detectFrom = "en"
    var automaticallySelectedTarget: Bool?
    var systemTargetVariant: String?
    var image: Data?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var wantsOCRLayout: Bool?
    var sessionOptions: [String: String] = [:]
    var store: BobPluginStore?

    enum CodingKeys: String, CodingKey {
        case service, inspect, validate, text, from, to, detectFrom, image, pixelWidth, pixelHeight, wantsOCRLayout, sessionOptions
        case automaticallySelectedTarget, systemTargetVariant
    }
}

// The transport is worker metadata. Only BobJob is exposed to the JavaScript runtime.
struct BobWorkerInput: Codable {
    let job: BobJob
    let proxy: TranslationServiceProxy?

    init(_ job: BobJob, defaults: UserDefaults = .standard) throws {
        self.job = job
        if job.inspect || BobLocalModelServer.allCases.contains(where: { $0.serviceID == job.service.id }) {
            proxy = nil
        } else {
            proxy = try TranslationServiceProxy.current(in: defaults)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.job) {
            job = try container.decode(BobJob.self, forKey: .job)
            proxy = try container.decodeIfPresent(TranslationServiceProxy.self, forKey: .proxy)
        } else {
            // Accept original, unwrapped jobs from command-line clients.
            job = try BobJob(from: decoder)
            proxy = nil
        }
    }
}

struct BobValidation: Codable {
    let passed: Bool
    var message: String?
    var troubleshootingLink: String?
    var helpURL: URL? {
        guard let value = troubleshootingLink, let url = URL(string:value), url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

struct BobReply: Codable {
    var hasValidation: Bool?
    var declaredTimeout: Double?
    var validation: BobValidation?
    var languages: [String]?
    var text: String?
    var format: TranslationContentFormat?
    var dictionary: TranslationDictionary?
    var reasoning: String?
    var audio: Data?
    var error: String?
    var sourceLanguage: String?
    var targetLanguage: String?
    var privateFiles: BobPrivateFiles?
    var supportsOCRBounds: Bool?
    var ocrLayout: BobOCRLayout?
    var imageTranslation: BobImageTranslationPayload?
}

struct BobImageTranslationPayload: Codable, Sendable {
    let sourceText: String
    let text: String
    let image: Data
}

struct BobOCRLayout: Codable, Sendable {
    struct Bounds: Codable, Sendable {
        let minX: Double
        let minY: Double
        let maxX: Double
        let maxY: Double
    }

    struct Line: Codable, Sendable {
        let text: String
        let bounds: Bounds?
    }

    struct Paragraph: Codable, Sendable {
        let lines: [Line]
        let bounds: Bounds?
    }

    struct Region: Codable, Sendable {
        let paragraphs: [Paragraph]
        let bounds: Bounds?
    }

    let lines: [Line]?
    let regions: [Region]?

    enum TextStyle: String, CaseIterable, Sendable {
        case lines = "Keep Original Lines"
        case provider = "Use Service Paragraphs"
        case local = "Reconstruct with Naveway"

        init(provider: Bool, local: Bool) {
            self = provider ? .provider : (local ? .local : .lines)
        }
    }

    var reconstructedText: String {
        if let lines { return Self.reconstruct(lines) }
        return (regions ?? []).map { Self.reconstruct($0.paragraphs.flatMap(\.lines)) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    private static func reconstruct(_ lines: [Line]) -> String {
        // Preserve region order. Without complete line positions the source breaks are safer.
        var positioned: [ImageTextRecognition.Line] = []
        for line in lines {
            guard let rect = line.bounds?.visionRect,
                  !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !line.text.contains(where: \.isNewline) else {
                return lines.map(\.text).joined(separator: "\n")
            }
            positioned.append(.init(text: line.text, bounds: rect))
        }
        return ImageTextRecognition.paragraphs(from: positioned)
    }

    var textByParagraph: String {
        if let lines { return lines.map(\.text).joined(separator: "\n") }
        return (regions ?? []).flatMap(\.paragraphs)
            .map { $0.lines.map(\.text).joined(separator: "\n") }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }
}

enum BobPluginRunner {
    static func inspected(_ package: BobPluginPackage, executable: URL? = Bundle.main.executableURL) async throws -> BobPluginPackage {
        let reply = try await invoke(BobJob(service: BobService(package: package), inspect: true), timeout: 8, executable: executable)
        var inspected = package
        if package.info.category == .ocr { inspected.supportsOCRBounds = reply.supportsOCRBounds ?? false }
        if package.info.category == .imageTranslate {
            inspected.imageTranslationTargets = reply.languages?.filter { $0 != "auto" }
        }
        return inspected
    }

    static func invoke(_ job: BobJob, timeout: TimeInterval? = nil, executable: URL? = Bundle.main.executableURL,
                       onProgress: TranslationComparisonService.Progress? = nil) async throws -> BobReply {
        try Task.checkCancellation()
        guard job.inspect || job.validate == true || job.service.enabled else { throw BobPluginFailure("Enable this plugin before running it.") }
        guard let executable else { throw BobPluginFailure("Cannot find the Naveway plugin worker.") }
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = folder.appendingPathComponent("request")
            let output = folder.appendingPathComponent("response")
            try JSONEncoder().encode(BobWorkerInput(job)).write(to: input)
            guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let inputHandle = try FileHandle(forReadingFrom: input)
            let outputHandle = try FileHandle(forWritingTo: output)
            defer { try? inputHandle.close(); try? outputHandle.close() }
            try Task.checkCancellation()
            let progress = onProgress.map { _ in BobProgressFile(directory: folder) }
            let arguments = ["--bob-plugin-worker", progress == nil ? "--job-lifecycle" : "--stream-progress"]
            let worker = try WorkerProcess.launch(executable: executable, arguments: arguments, input: inputHandle.fileDescriptor,
                                                  output: outputHandle.fileDescriptor, directory: folder)
            let declared = folder.appendingPathComponent("query-timeout")
            let canChangeDeadline = timeout == nil && !job.inspect && job.validate != true
            let exitStatus = try await worker.wait(timeout: timeout ?? 60, timeoutError: BobPluginFailure("Plugin timed out."), declaredTimeout: canChangeDeadline ? {
                guard let data = try? Data(contentsOf:declared), data.count <= 32 else { return nil }
                return Double(String(decoding:data,as:UTF8.self))
            } : nil, onStop: {
                _ = FileManager.default.createFile(atPath:folder.appendingPathComponent("cancelled").path,contents:nil)
            }) {
                if let onProgress, !Task.isCancelled, var value = progress?.take() {
                    if value.format == .markdown { value.markdownSource = BobMarkdownSource(job.service) }
                    await onProgress(value)
                }
            }
            try Task.checkCancellation()
            let values = try output.resourceValues(forKeys: [.fileSizeKey])
            guard exitStatus == 0, (values.fileSize ?? 0) < 16 * 1024 * 1024,
                  let result = try? JSONDecoder().decode(BobReply.self, from: Data(contentsOf: output)) else {
                throw BobPluginFailure("The plugin worker stopped without returning a valid response.")
            }
            if let error = result.error { throw BobPluginFailure(error) }
            if let files = result.privateFiles, !job.inspect, job.validate != true, let store = job.store {
                try await store.savePrivateFiles(files, for: job.service)
            }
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
            let request = try JSONDecoder().decode(BobWorkerInput.self, from: bytes)
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            let progress = CommandLine.arguments.dropFirst(2).first == "--stream-progress" ? BobProgressFile(directory: directory) : nil
            let mode = CommandLine.arguments.dropFirst(2).first
            let marker = directory.appendingPathComponent("cancelled")
            result = try evaluate(request.job, serviceProxy: request.proxy, cancelled: {
                (mode == "--stream-progress" || mode == "--job-lifecycle") && FileManager.default.fileExists(atPath:marker.path)
            }, onTimeout: { seconds in
                guard mode == "--stream-progress" || mode == "--job-lifecycle" else { return }
                try? Data(String(seconds).utf8).write(to:directory.appendingPathComponent("query-timeout"),options:.atomic)
            }, onProgress: progress.map { channel in { channel.publish($0) } })
            progress?.flush()
        } catch { result = BobReply(error: error.localizedDescription) }
        if let json = try? JSONEncoder().encode(result) { FileHandle.standardOutput.write(json) }
    }

    static func evaluate(_ job: BobJob, protocols: [AnyClass]? = nil, socketConnect: BobWebSockets.Connect? = nil,
                         localCatalog: BobLocalModelCatalog? = nil, serviceProxy: TranslationServiceProxy? = nil,
                         cancelled: @escaping () -> Bool = { false }, onTimeout: ((Double) -> Void)? = nil, onProgress: ((TranslationComparisonPayload) -> Void)? = nil) throws -> BobReply {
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
        let partial: @convention(block) (String) -> Void = { json in
            guard let onProgress, finished == nil, !job.inspect, job.service.package.info.category == .translate,
                  json.utf8.count <= 512 * 1024,
                  let value = try? JSONDecoder().decode(TranslationComparisonPayload.self, from: Data(json.utf8)) else { return }
            onProgress(value)
        }
        context.setObject(partial, forKeyedSubscript: "__bobPartial" as NSString)
        let deadline: @convention(block) (Double) -> Void = { value in
            if value.isFinite, (30...300).contains(value), !job.inspect, job.validate != true { onTimeout?(value) }
        }
        context.setObject(deadline,forKeyedSubscript:"__bobDeadline" as NSString)
        let localModel: BobLocalModelAccess?
        if !job.inspect, BobLocalModelServer.allCases.contains(where: { $0.serviceID == job.service.id }) {
            localModel = try (localCatalog ?? .bundled).access(for: job.service)
        } else { localModel = nil }
        let hosts = job.inspect || localModel != nil ? [] : job.service.hosts
        let proxy = localModel == nil && !job.inspect ? serviceProxy : nil
        let http = BobPluginHTTP(hosts: hosts, protocols: protocols, localModel: localModel, serviceProxy: proxy,
                                 imageTranslation: job.service.package.info.category == .imageTranslate)
        let send: @convention(block) (String, JSValue) -> String = { spec, check in
            http.request(spec, cancelled: { check.call(withArguments:[])?.toBool() ?? false })
        }
        let stream: @convention(block) (String, JSValue, JSValue) -> String = { spec, callback, check in
            http.request(spec, cancelled: { check.call(withArguments:[])?.toBool() ?? false }) { bytes, text in
                callback.call(withArguments: [bytes.base64EncodedString(), text])?.toBool() ?? false
            }
        }
        context.setObject(stream, forKeyedSubscript: "__bobStreamHTTP" as NSString)
        let encode: @convention(block) (String) -> String = { Data($0.utf8).base64EncodedString() }
        let decode: @convention(block) (String) -> String? = {
            guard let data = Data(base64Encoded: $0) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        context.setObject(done, forKeyedSubscript: "__bobDone" as NSString)
        context.setObject(send, forKeyedSubscript: "__bobHTTP" as NSString)
        context.setObject(encode, forKeyedSubscript: "__bobEncode" as NSString)
        context.setObject(decode, forKeyedSubscript: "__bobDecode" as NSString)
        let files = BobVirtualFiles(job: job)
        let file: @convention(block) (String) -> String = { files.request($0) }
        let crypto: @convention(block) () -> String? = { BobBuiltinResources.crypto }
        let random: @convention(block) (Int) -> String? = { count in
            guard (0...65_536).contains(count) else { return nil }
            if count == 0 { return "" }
            var bytes = [UInt8](repeating: 0, count: count)
            guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return nil }
            return Data(bytes).base64EncodedString()
        }
        context.setObject(file, forKeyedSubscript: "__bobFile" as NSString)
        context.setObject(crypto, forKeyedSubscript: "__bobCryptoSource" as NSString)
        context.setObject(random, forKeyedSubscript: "__bobRandom" as NSString)
        let sockets = BobWebSockets(hosts: hosts, connect: socketConnect, serviceProxy: proxy)
        defer { sockets.shutdown() }
        let socketCommand: @convention(block) (String) -> String = { sockets.command($0) }
        let clock: @convention(block) () -> Double = { ProcessInfo.processInfo.systemUptime }
        let isCancelled: @convention(block) () -> Bool = { cancelled() }
        context.setObject(socketCommand, forKeyedSubscript:"__bobSockets" as NSString)
        context.setObject(clock, forKeyedSubscript:"__bobClock" as NSString)
        context.setObject(isCancelled, forKeyedSubscript:"__bobCancelled" as NSString)
        context.setObject(BobHostEnvironment.json(), forKeyedSubscript:"__bobHostEnvironment" as NSString)
        context.evaluateScript(BobRuntimeLibrary.source)
        let pump = context.evaluateScript(BobLifecycle.source)
        guard exception == nil else { throw BobPluginFailure("Cannot initialize plugin host.") }
        context.evaluateScript(BobPluginBridge.source)
        while finished == nil && exception == nil {
            // Async JS functions schedule Promise continuations on this context's run loop.
            if pump?.call(withArguments:[])?.toBool() == true { throw CancellationError() }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        if let exception { throw BobPluginFailure(String(exception.prefix(800))) }
        guard var finished else { throw BobPluginFailure("The plugin did not finish.") }
        if files.changed, job.validate != true, finished.error == nil { finished.privateFiles = files.state }
        return finished
    }
}
