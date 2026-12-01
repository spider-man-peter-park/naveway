import Darwin
import Foundation
import Testing
@testable import Naveway

struct BobPluginTests {
    private struct Fixture {
        let root: URL
        let file: URL
        let executable: URL

        init(kind: BobPluginKind, script: String, version: String = "1.0", helper: String? = nil, id: String? = nil) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let contents = root.appendingPathComponent("contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            file = root.appendingPathComponent("fixture.bobplugin")
            let manifest: [String: Any] = ["identifier": id ?? ("example.naveway." + kind.rawValue), "version": version,
                "category": kind.rawValue, "name": "Fixture", "sampleSource": "original", "options": [
                    ["identifier": "prefix", "type": "text", "title": "Prefix", "defaultValue": "default", "textConfig": ["type": "visible"]],
                    ["identifier": "secret", "type": "text", "title": "Token"]
                ]]
            try JSONSerialization.data(withJSONObject: manifest).write(to: contents.appendingPathComponent("info.json"))
            try script.write(to: contents.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
            if let helper { try helper.write(to: contents.appendingPathComponent("helper.js"), atomically: true, encoding: .utf8) }
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = contents
            zip.arguments = ["-q", "-r", file.path, "."]
            try zip.run()
            zip.waitUntilExit()
            guard zip.terminationStatus == 0 else { throw BobPluginFailure("Fixture ZIP failed.") }
            let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            executable = packageRoot.appendingPathComponent(".build/debug/Naveway")
        }

        func close() { try? FileManager.default.removeItem(at: root) }
        func service() throws -> BobService { BobService(package: try BobPluginArchive.read(file), enabled: true) }
    }

    @Test func installsRunsUpdatesAndRemovesExternalJavaScript() async throws {
        let first = try Fixture(kind: .translate, script: """
            const helper = require('./helper');
            exports.supportLanguages = () => ['auto','en','fr'];
            if ($info.sampleSource !== "original" || typeof $file.read !== "function") throw Error("Unexpected environment");
            exports.translate = q => q.onCompletion({result:{content:{format:'plain',text:$option.prefix + ':' + helper.render(q)}}});
            """, helper: "exports.render = q => q.detectTo + ':' + q.originalText.toUpperCase();")
        defer { first.close() }
        let package = try BobPluginArchive.read(first.file)
        let store = BobPluginStore(file: first.root.appendingPathComponent("state/services.json"))
        let inspection = try await BobPluginRunner.invoke(BobJob(service: BobService(package: package), inspect: true), executable: first.executable)
        #expect(inspection.languages == ["auto", "en", "fr"])
        try await store.install(package)
        let initially = try #require(try await store.list().first)
        #expect(!initially.enabled)
        await #expect(throws: BobPluginFailure.self) {
            try await BobPluginRunner.invoke(BobJob(service: initially, inspect: false), executable: first.executable)
        }
        try await store.configure(id: package.id, version: "1.0", enabled: true, options: ["prefix": "checked", "secret": "ephemeral"], hosts: ["api.example.org"])
        let reopened = BobPluginStore(file: first.root.appendingPathComponent("state/services.json"))
        let active = try #require(try await reopened.list().first)
        #expect(active.options["secret"] == nil)
        var job = BobJob(service: active, inspect: false)
        job.text = "bonjour"; job.to = "en"; job.detectFrom = "fr"
        let reply = try await BobPluginRunner.invoke(job, executable: first.executable)
        #expect(reply.text == "checked:en:BONJOUR")
        let update = try Fixture(kind: .translate, script: "function supportLanguages(){return ['en']} function translate(q,c){c({result:{toParagraphs:[q.text]}})}", version: "1.1")
        defer { update.close() }
        try await store.install(BobPluginArchive.read(update.file))
        let updated = try #require(try await reopened.list().first)
        #expect(updated.package.info.version == "1.1")
        #expect(!updated.enabled && updated.hosts.isEmpty)
        try await reopened.configure(id: package.id, version: "1.1", enabled: true, options: [:], hosts: [])
        var legacy = BobJob(service: try #require(try await reopened.list().first), inspect: false)
        legacy.text = "legacy result"
        #expect(try await BobPluginRunner.invoke(legacy, executable: update.executable).text == "legacy result")
        await #expect(throws: BobPluginFailure.self) { try await reopened.install(package) }
        #expect(try await reopened.list().first?.enabled == true)
        try await reopened.remove(id: package.id)
        #expect(try await store.list().isEmpty)
    }

    @Test func modernContentKeepsMarkdownVerbatimAndUsesOriginalLineStructure() async throws {
        let package = try Fixture(kind: .translate, script: #"""
            function supportLanguages() { return ['en','fr']; }
            function translate(q, done) {
              if (q.text.startsWith('markdown')) {
                done({result:{content:{ format:'markdown', text:'  ## Titre\n**gras**\n![photo](https://example.org/i.png)\n' },
                              toParagraphs:['ignored legacy'] }});
              } else if (q.text.startsWith('plain')) {
                done({result:{content:{text:'  raw\n\nspacing  '}, toParagraphs:['ignored']}});
              } else if (q.text.startsWith('legacy')) {
                done({result:{toParagraphs:['', ' un ', ' deux ']}});
              } else if (q.text.startsWith('mismatch')) {
                done({result:{content:{format:'lines', text:'first\n\nsecond\nthird'}}});
              } else if (q.text.startsWith('unsupported')) {
                done({result:{content:{format:'unexpected', text:'do not show'}}});
              } else {
                done({result:{content:{format:'lines', text:' un \r\n \r\n deux '}}});
              }
            }
            """#)
        defer { package.close() }
        var job = BobJob(service: try package.service(), inspect: false)
        job.to = "fr"
        job.text = "markdown"
        let markdown = try await BobPluginRunner.invoke(job, executable: package.executable)
        #expect(markdown.format == .markdown)
        #expect(markdown.text == "  ## Titre\n**gras**\n![photo](https://example.org/i.png)\n")

        job.text = "plain"
        let plain = try await BobPluginRunner.invoke(job, executable: package.executable)
        #expect(plain.format == .plain)
        #expect(plain.text == "  raw\n\nspacing  ")

        job.text = "legacy\n\nsecond"
        let legacy = try await BobPluginRunner.invoke(job, executable: package.executable)
        #expect(legacy.format == .lines)
        #expect(legacy.text == " un \n\n deux ")

        job.text = "line\nsecond"
        let lines = try await BobPluginRunner.invoke(job, executable: package.executable)
        #expect(lines.format == .lines)
        #expect(lines.text == " un \n deux ")

        job.text = "mismatch\n\ntwo"
        let mismatch = try await BobPluginRunner.invoke(job, executable: package.executable)
        #expect(mismatch.text == "first\nsecond\nthird")

        job.text = "unsupported"
        let unsupported = job
        await #expect(throws: BobPluginFailure.self) { try await BobPluginRunner.invoke(unsupported, executable: package.executable) }
    }

    @Test func supportsTopLevelOCRTextsAndRequiresAnExplicitHTTPSGrantForSpeechURLs() async throws {
        let ocr = try Fixture(kind: .ocr, script: """
            function supportLanguages() { return ['en']; }
            function ocr(q, done) { done({result:{texts:[{text:'first'},{text:'second'}],
              regionInfos:[{paragraphInfos:[{texts:[{text:'ignored legacy'}]}]}]}}); }
            """)
        defer { ocr.close() }
        var recognize = BobJob(service: try ocr.service(), inspect: false)
        recognize.image = Data([1, 2, 3])
        #expect(try await BobPluginRunner.invoke(recognize, executable: ocr.executable).text == "first\nsecond")

        let tts = try Fixture(kind: .tts, script: """
            function supportLanguages() { return ['en']; }
            function tts(q, done) { done({result:{type:'url',value:'https://example.org/audio.mp3'}}); }
            """)
        defer { tts.close() }
        var speak = BobJob(service: try tts.service(), inspect: false)
        speak.text = "hello"
        do {
            _ = try await BobPluginRunner.invoke(speak, executable: tts.executable)
            Issue.record("An audio result URL must still require its HTTPS host grant.")
        } catch {
            #expect(error.localizedDescription.contains("HTTPS permission"))
        }
    }

    @Test func imageAndSpeechCallbacksReachTheirNativeResults() async throws {
        let ocr = try Fixture(kind: .ocr, script: """
            function supportLanguages() { return ['auto','en']; }
            function ocr(q, done) { done({result:{regionInfos:[{paragraphInfos:[{texts:[
                {text:q.pixelWidth+'x'+q.pixelHeight},{text:q.image.toBase64().slice(0,8)}
            ]}]}]}}); }
            """)
        defer { ocr.close() }
        var job = BobJob(service: try ocr.service(), inspect: false)
        job.image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
        job.pixelWidth = 1; job.pixelHeight = 1
        let lines = try await BobPluginRunner.invoke(job, executable: ocr.executable)
        #expect(lines.text == "1x1\niVBORw0K")
        let audio = Data(base64Encoded: "UklGRiYAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQIAAACAgA==")!
        let tts = try Fixture(kind: .tts, script: """
            function supportLanguages() { return ['en']; }
            function tts(q, done) {
                if (q.text !== 'speak' || q.lang !== 'en') return done({error:{type:'param',message:'wrong query'}});
                done({result:{type:'base64',value:'\(audio.base64EncodedString())'}});
            }
            """)
        defer { tts.close() }
        var speech = BobJob(service: try tts.service(), inspect: false)
        speech.text = "speak"
        let sound = try await BobPluginRunner.invoke(speech, executable: tts.executable)
        #expect(sound.audio == audio)
    }

    @Test func optionalVaultAndSessionFeedNormalWorkflowAdapters() async throws {
        let package = try Fixture(kind: .translate, script: """
            function supportLanguages(){return ['en','fr']}
            function translate(q,done){done({result:{from:'en',to:'fr-CA',toParagraphs:[$option.secret + ':' + q.text]}})}
            """)
        defer { package.close() }
        let failure = try Fixture(kind: .translate, script: """
            function supportLanguages(){return ['en','fr']}
            function translate(q,done){done({error:{message:'fixture unavailable'}})}
            """, id: "example.naveway.failure")
        defer { failure.close() }
        let vault = FixtureVault()
        let file = package.root.appendingPathComponent("state/services.json")
        let store = BobPluginStore(file: file, vault: vault)
        let plugin = try package.service()
        let other = try failure.service()
        try await store.install(plugin.package)
        try await store.install(other.package)
        try await store.configure(id: plugin.id, version: "1.0", enabled: true, options: ["secret": "fixture-private"], hosts: [])
        try await store.configure(id: other.id, version: "1.0", enabled: true, options: [:], hosts: [])
        let adapters = try await BobWorkflowServices.translationAdapters(store: store, executable: package.executable)
        let selected = try TranslationComparisonSelection(Array(adapters.reversed()))
        let request = TranslationComparisonRequest(text: "hi", sourceLanguage: nil, targetLanguage: "fr")
        let rows = await TranslationComparison.run(request, using: selected)
        #expect(rows.map(\.id) == ["bob." + other.id, "bob." + plugin.id])
        #expect(rows.map(\.outcome) == [.failed("fixture unavailable"), .translated(.init(text: "fixture-private:hi", detectedSourceLanguage: "en", reportedTargetLanguage: "fr-CA"))])
        let reopened = BobPluginStore(file: file, vault: vault)
        #expect(try await reopened.runnable(id: plugin.id, kind: .translate).sessionOptions.isEmpty)
        try await store.configure(id: plugin.id, version: "1.0", enabled: true, options: ["secret": "fixture-private"], hosts: [], rememberSecrets: true)
        #expect(try await reopened.runnable(id: plugin.id, kind: .translate).sessionOptions["secret"] == "fixture-private")
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("fixture-private"))
        try await store.configure(id: plugin.id, version: "1.0", enabled: false, options: ["secret": "session"], hosts: [])
        #expect(vault.isEmpty)
        await #expect(throws: BobPluginFailure.self) { try await adapters[0].translate(request) }
    }

    @Test func cachedTranslationAdapterCannotRunAnUpdatedPackage() async throws {
        let old = try Fixture(kind: .translate, script: """
            function supportLanguages(){return ['en','fr']}
            function translate(q,done){done({result:{toParagraphs:['old']}})}
            """, version: "1.0")
        defer { old.close() }
        let new = try Fixture(kind: .translate, script: """
            function supportLanguages(){return ['en','fr']}
            function translate(q,done){done({result:{toParagraphs:['new']}})}
            """, version: "2.0")
        defer { new.close() }
        let store = BobPluginStore(file: old.root.appendingPathComponent("state.json"), vault: FixtureVault())
        let original = try old.service()
        try await store.install(original.package)
        try await store.configure(id: original.id, version: "1.0", enabled: true, options: [:], hosts: [])
        let cached = try #require(try await BobWorkflowServices.translationAdapters(store: store, executable: old.executable).first)
        try await store.install(new.service().package)
        try await store.configure(id: original.id, version: "2.0", enabled: true, options: [:], hosts: [])

        let request = TranslationComparisonRequest(text: "hello", sourceLanguage: "en", targetLanguage: "fr")
        await #expect(throws: BobPluginFailure.self) { try await cached.translate(request) }
        let current = try #require(try await BobWorkflowServices.translationAdapters(store: store, executable: new.executable).first)
        #expect(try await current.translate(request).text == "new")
    }

    @Test func standardOCRAndSpeechInvokeTheirSelectedPackages() async throws {
        let ocr = try Fixture(kind: .ocr, script: """
            function supportLanguages(){return ['en']}
            function ocr(q,done){done({result:{texts:[{text:q.pixelWidth+' by '+q.pixelHeight}]}})}
            """)
        defer { ocr.close() }
        let speech = try Fixture(kind: .tts, script: """
            function supportLanguages(){return ['en']}
            function tts(q,done){done({result:{type:'base64',value:$data.fromUTF8(q.lang+':'+q.text).toBase64()}})}
            """)
        defer { speech.close() }
        let store = BobPluginStore(file: ocr.root.appendingPathComponent("state.json"), vault: FixtureVault())
        for fixture in [ocr, speech] {
            let s = try fixture.service()
            try await store.install(s.package)
            try await store.configure(id: s.id, version: "1.0", enabled: true, options: [:], hosts: [])
        }
        let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        #expect(try await BobWorkflowServices.recognize(image, with: ocr.service().id, store: store, executable: ocr.executable) == "1 by 1")
        let bytes = try await BobWorkflowServices.speech("ordinary workflow", language: "en", with: speech.service().id, store: store, executable: speech.executable)
        #expect(String(decoding: bytes, as: UTF8.self) == "en:ordinary workflow")
    }

    @Test func packageValidationRejectsUnsupportedVersionsAndOversizedScripts() throws {
        let invalidVersion = try Fixture(kind: .translate, script: "function translate() {}", version: "1.0???")
        defer { invalidVersion.close() }
        #expect(throws: BobPluginFailure.self) { try BobPluginArchive.read(invalidVersion.file) }
        let oversized = try Fixture(kind: .translate, script: String(repeating: " ", count: 2 * 1024 * 1024 + 1))
        defer { oversized.close() }
        #expect(throws: BobPluginFailure.self) { try BobPluginArchive.read(oversized.file) }
    }

    @Test func repeatedConcurrentWorkerSuccessTimeoutAndCancellationActuallyReapChildren() async throws {
        let fixture = try Fixture(kind: .translate, script: """
            function supportLanguages(){return ['en']}
            function translate(q,done){
                if (q.text === 'wait') { while(true){} }
                done({result:{toParagraphs:['ok']}});
            }
            """)
        defer { fixture.close() }
        let service = try fixture.service()
        for _ in 0..<3 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<9 {
                    group.addTask {
                        let mode = index % 3
                        var job = BobJob(service: service, inspect: false)
                        job.text = mode == 0 ? "finish" : "wait"
                        let token = UUID().uuidString
                        let input = fixture.root.appendingPathComponent(token + ".input")
                        let output = fixture.root.appendingPathComponent(token + ".output")
                        try JSONEncoder().encode(job).write(to: input)
                        try Data().write(to: output)
                        let reader = try FileHandle(forReadingFrom: input)
                        let writer = try FileHandle(forWritingTo: output)
                        defer { try? reader.close(); try? writer.close() }
                        let child = try BobChildProcess.launch(executable: fixture.executable, input: reader.fileDescriptor, output: writer.fileDescriptor)
                        if mode == 0 {
                            #expect(try await child.wait(timeout: 15) == 0)
                            #expect(try JSONDecoder().decode(BobReply.self, from: Data(contentsOf: output)).text == "ok")
                        } else if mode == 1 {
                            await #expect(throws: BobPluginFailure.self) { try await child.wait(timeout: 0.13) }
                        } else {
                            let waiting = Task { try await child.wait(timeout: 15) }
                            try await Task.sleep(for: .milliseconds(40))
                            waiting.cancel()
                            await #expect(throws: CancellationError.self) { try await waiting.value }
                        }
                        var status: Int32 = 0
                        let remaining = waitpid(child.pid, &status, WNOHANG)
                        let code = errno
                        #expect(remaining == -1 && code == ECHILD)
                    }
                }
                try await group.waitForAll()
            }
        }
    }

    @Test func deniesUnapprovedNetworkAndTerminatesAnUnresponsivePlugin() async throws {
        let denied = try Fixture(kind: .translate, script: """
            function supportLanguages(){return ['en']}
            function translate(q,done){
                $http.get({url:'https://example.org',handler:r=>done({error:{message:r.error.message}})});
            }
            """)
        defer { denied.close() }
        do {
            _ = try await BobPluginRunner.invoke(BobJob(service: try denied.service(), inspect: false), executable: denied.executable)
            Issue.record("Network should require an exact host grant")
        } catch { #expect(error.localizedDescription.contains("HTTPS permission")) }
        let wait = try Fixture(kind: .translate, script: "function supportLanguages(){return ['en']} function translate(){while(true){}}")
        defer { wait.close() }
        do {
            _ = try await BobPluginRunner.invoke(BobJob(service: try wait.service(), inspect: false), timeout: 0.7, executable: wait.executable)
            Issue.record("An unresponsive worker must not outlive its deadline")
        } catch { #expect(error.localizedDescription.contains("timed out")) }
    }
}

private final class FixtureVault: BobSecretVault, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: [String: String]] = [:]
    var isEmpty: Bool { lock.withLock { entries.isEmpty } }
    func load(account: String) throws -> [String: String] { lock.withLock { entries[account] ?? [:] } }
    func save(_ secrets: [String: String], account: String) throws { lock.withLock { entries[account] = secrets } }
    func remove(account: String) throws { lock.withLock { entries[account] = nil } }
}
