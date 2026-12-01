import CryptoKit
import Darwin
import Foundation
import Testing
@testable import Naveway

struct BobPluginTests {
    private struct Fixture {
        let root: URL
        let file: URL
        let executable: URL

        init(kind: BobPluginKind, script: String, version: String = "1.0", helper: String? = nil, id: String? = nil, assets: [String: Data] = [:], appcast:String? = nil, manifestOptions:[[String:Any]]? = nil) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let contents = root.appendingPathComponent("contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            file = root.appendingPathComponent("fixture.bobplugin")
            var manifest: [String: Any] = ["identifier": id ?? ("example.naveway." + kind.rawValue), "version": version,
                "category": kind.rawValue, "name": "Fixture", "sampleSource": "original", "options": [
                    ["identifier": "prefix", "type": "text", "title": "Prefix", "defaultValue": "default", "textConfig": ["type": "visible"]],
                    ["identifier": "secret", "type": "text", "title": "Token"]
                ]]
            manifest["appcast"] = appcast
            if let manifestOptions { manifest["options"] = manifestOptions }
            try JSONSerialization.data(withJSONObject: manifest).write(to: contents.appendingPathComponent("info.json"))
            try script.write(to: contents.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
            if let helper { try helper.write(to: contents.appendingPathComponent("helper.js"), atomically: true, encoding: .utf8) }
            for (path, bytes) in assets {
                let target = contents.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: target)
            }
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

    @Test func dictionaryOnlyAndCombinedAnswersSurviveHistory() async throws {
        let package = try Fixture(kind: .translate, script: #"""
            function supportLanguages() { return ["auto","en","fr"]; }
            function translate(q, done) {
              const d = {word:"entry", phonetics:[{type:"uk",value:"ɛ"}], parts:[{part:"n.",means:["meaning"]}],
                exchanges:[{name:"plural",words:["entries"]}], relatedWordParts:[{part:"related",words:[{word:"record",means:["item"]}]}],
                additions:[{name:"Example",value:"An entry."}]};
              done({result:q.text === "both" ? {toDict:d, content:{format:"markdown",text:"**hello**"}} : {toDict:d}});
            }
            """#)
        defer { package.close() }
        var job = BobJob(service: try package.service(), inspect: false)
        job.text = "one"
        job.to = "fr"
        let first = try await BobPluginRunner.invoke(job, executable: package.executable)
        let entry = try #require(first.dictionary)
        #expect(first.text == entry.plainText && entry.groups.count == 5)
        #expect(entry.groups[3].values == ["record · item"])
        job.text = "both"
        let both = try await BobPluginRunner.invoke(job, executable: package.executable)
        #expect(both.text == "**hello**" && both.format == .markdown && both.dictionary == entry)
        var history = TranslationHistory()
        history.record(source:"both", result:"**hello**", provider:"fixture", language:"fr", format:.markdown, dictionary:entry)
        let saved = try JSONDecoder().decode(TranslationHistory.self, from: JSONEncoder().encode(history))
        #expect(saved.entries.first?.dictionary == entry)
        #expect(saved.exportMarkdown(.history).contains("### Dictionary"))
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

extension BobPluginTests {
    @Test func externalBundleReadsBundledModulesBinaryAssetsAndPrivateCache() async throws {
        let plugin = try Fixture(kind: .translate, script: #"""
            const C = require('crypto-js'), u = require('$util'), helper = require('/lib/helper');
            exports.supportLanguages = () => ['en'];
            exports.translate = (q, done) => {
              const result = text => done({result:{toParagraphs:[text]}});
              const cache = '$sandbox/session/value';
              const check = (v, reason) => { if (!v) throw Error(reason); };
              if (q.text === 'read') return result($file.read(cache)?.toUTF8() || 'empty');
              if (q.text === 'rollback') {
                $file.write({path:cache,data:$data.fromUTF8('changed')});
                return done({error:{message:'fixture failure'}});
              }
              check(helper.location === '/lib/helper.js:/lib', 'module path');
              check($file.isDirectory('/assets') && $file.list('/assets').includes('bytes.bin'), 'assets');
              const input = $file.read('/assets/bytes.bin');
              check(input.length === 3 && input.toHex(true) === '00FF41', 'binary package asset');
              const clone = $data.fromData(input);
              clone.writeUInt8(66,2);
              const tail = clone.subData(2,3);
              tail.appendData($data.fromUTF8('猫'));
              check(tail.toUTF8() === 'B猫' && input.readUInt8(2) === 65, 'independent data');
              check($data.fromHex('ff00').toBase64() === '/wA=' && $data.fromBase64('/wA=').toByteArray()[0] === 255,'binary encodings');
              check(u.type(new Map()) === 'map' && u.get({a:{b:3}},['a','b']) === 3 && $util.isNil(null), 'utility module');
              check($text.base64Decode($text.base64Encode('été')) === 'été', 'UTF-8');
              check(C.SHA256('abc').toString()==='ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad','SHA-256');
              check(C.lib.WordArray.random(8).sigBytes === 8, 'secure random');
              check(!$file.exists('/etc') && !$file.exists('$sandbox/../data'), 'isolation');
              check(!$file.write({path:'/assets/bytes.bin',data:tail}), 'read-only bundle');
              check($file.mkdir('$sandbox/session') && $file.copy({src:'/assets/bytes.bin',dst:'$sandbox/session/temp'}), 'copy');
              check($file.move({src:'$sandbox/session/temp',dst:'$sandbox/session/moved'}) && $file.delete('$sandbox/session/moved'), 'move/delete');
              check($file.write({path:cache,data:$data.fromUTF8(q.text)}), 'persist');
              result($file.list('$sandbox/session').join(','));
            };
            """#, assets: ["lib/helper.js": Data("exports.location = __filename + ':' + __dirname".utf8),
                           "assets/bytes.bin": Data([0,255,65])])
        defer { plugin.close() }
        let package = try BobPluginArchive.read(plugin.file)
        let location = plugin.root.appendingPathComponent("services/state.json")
        let vault = FixtureVault()
        let store = BobPluginStore(file: location, vault: vault)
        try await store.install(package)
        try await store.configure(id: package.id, version: "1.0", enabled: true, options: [:], hosts: [])
        func query(_ input: String, _ serviceStore: BobPluginStore) async throws -> String? {
            var job = try await serviceStore.runnable(id: package.id, kind: .translate)
            job.text = input
            return try await BobPluginRunner.invoke(job, executable: plugin.executable).text
        }
        var stale = try await store.runnable(id: package.id, kind: .translate)
        stale.text = "stale"
        #expect(try await query("saved", store) == "value")
        let reopened = BobPluginStore(file: location, vault: vault)
        #expect(try await query("read", reopened) == "saved")
        await #expect(throws: BobPluginFailure.self) { try await BobPluginRunner.invoke(stale, executable: plugin.executable) }
        await #expect(throws: BobPluginFailure.self) { try await query("rollback", store) }
        #expect(try await query("read", reopened) == "saved")

        let peer = try Fixture(kind: .translate, script: """
            function supportLanguages(){return ['en']}
            function translate(q,done){done({result:{toParagraphs:[$file.read('$sandbox/session/value')?.toUTF8() || 'empty']}})}
            """, id: "example.naveway.peer")
        defer { peer.close() }
        let peerPackage = try BobPluginArchive.read(peer.file)
        try await store.install(peerPackage)
        try await store.configure(id: peerPackage.id, version: "1.0", enabled: true, options: [:], hosts: [])
        let other = try await store.runnable(id: peerPackage.id, kind: .translate)
        #expect(try await BobPluginRunner.invoke(other, executable: peer.executable).text == "empty")
        try await store.remove(id: package.id)
        try await store.install(package)
        try await store.configure(id: package.id, version: "1.0", enabled: true, options: [:], hosts: [])
        #expect(try await query("read", store) == "empty")
    }

    @Test func boundedVirtualFilesRejectPartialUpdatesAndDenyInspectionWrites() throws {
        let bundle = try Fixture(kind: .translate, script: "function supportLanguages(){return ['en']} function translate(){}")
        defer { bundle.close() }
        let service = try bundle.service()
        let writable = BobVirtualFiles(job: BobJob(service: service, inspect: false))
        let inspect = BobVirtualFiles(job: BobJob(service: service, inspect: true))
        func command(_ op: String, path: String, data: Data? = nil) throws -> String {
            var spec = ["op": op, "path": path]
            spec["data"] = data?.base64EncodedString()
            return String(decoding: try JSONSerialization.data(withJSONObject: spec), as: UTF8.self)
        }
        let cap = BobPrivateFiles.capacity
        let single = try command("write", path: "$sandbox/one", data: Data(repeating: 7,count: cap))
        #expect(inspect.request(single) == "null")
        #expect(writable.request(single) == "true")
        #expect(writable.request(try command("write", path:"$sandbox/two", data:Data([1]))) == "false")
        #expect(writable.state.files.count == 1)
        #expect(writable.state.files["one"]?.count == cap)
        for index in 1..<BobPrivateFiles.entryLimit { #expect(writable.request(try command("mkdir",path:"$sandbox/d\(index)")) == "true") }
        #expect(writable.request(try command("mkdir",path:"$sandbox/over-limit")) == "false")
        #expect(writable.request(try command("delete",path:"$sandbox")) == "false")
    }
}

extension BobPluginTests {
    @Test func installedPackageUsesBothHTTPCallbackStylesWithInMemoryTransport() throws {
        let fixture = try Fixture(kind:.translate, script: #"""
            function supportLanguages(){return ['en']}
            async function translate(q, done){
              try {
                const at = 'https://fixture.invalid';
                const callback = path => new Promise(resolve => $http.get({url:at+path,handler:resolve}));
                const binary = await callback('/binary');
                const plain = await $http.request({url:at+'/echo'});
                const json = await $http.post({url:at+'/json',body:{hello:'world'},timeout:1});
                const network = await callback('/timeout');
                let rejected;
                try {await $http.get({url:'https://other.invalid'})} catch(e){rejected=e}
                const fields = [binary.rawData.toHex(),$data.isData(binary.data),binary.response.statusCode,
                    binary.response.MIMEType,binary.response.expectedContentLength,plain.data,json.data.value,
                    network.error.code,!!network.error.debugMessage,rejected.message.includes('HTTPS permission')];
                done({result:{toParagraphs:[fields.join('|')]}});
              } catch(e){done({error:{message:e.message}})}
            }
            """#)
        defer { fixture.close() }
        var service = try fixture.service()
        service.hosts = ["fixture.invalid"]
        let job = BobJob(service:service, inspect:false)
        let reply = try BobPluginWorker.evaluate(job, protocols:[BobFixtureURLProtocol.self])
        #expect(reply.error == nil)
        #expect(reply.text == "00ff41|true|200|application/octet-stream|3|fixture text|ok|-1001|true|true")
    }
}

private actor StreamObservations {
    private var rows: [TranslationComparisonResult] = []
    private var texts: [String] = []
    func append(_ row: TranslationComparisonResult) { rows.append(row) }
    func append(text: String) { texts.append(text) }
    func results() -> [TranslationComparisonResult] { rows }
    func snapshots() -> [String] { texts }
}

extension BobPluginTests {
    @Test func parallelWorkersKeepCumulativeFramesOrderedAndFailuresWithinTheirOwnRows() async throws {
        let script = #"""
            function supportLanguages(){return ['en']}
            function translate(q,done){
              const wait = () => { const deadline = Date.now()+130; while (Date.now()<deadline) {} };
              const id = $info.identifier.split('.').pop();
              q.onStream({content:{text:''}});
              q.onStream({from:'en',to:'en',toParagraphs:[q.text+' '+id]}); wait();
              q.onStream({content:{text:q.text+' '+id+' two',format:'markdown'}}); wait();
              if (id === 'error') return done({error:{message:'service error'}});
              q.onCompletion({result:{from:'en',to:'en',content:{text:'final '+id}}});
              q.onStream({content:{text:'late update'}});
            }
            """#
        let success = try Fixture(kind:.translate,script:script,id:"test.stream.success")
        let failure = try Fixture(kind:.translate,script:script,id:"test.stream.error")
        defer { success.close(); failure.close() }
        let store = BobPluginStore(file:success.root.appendingPathComponent("state.json"),vault:FixtureVault())
        for fixture in [success,failure] {
            let package = try BobPluginArchive.read(fixture.file)
            try await store.install(package)
            try await store.configure(id:package.id,version:"1.0",enabled:true,options:[:],hosts:[])
        }
        let services = try await BobWorkflowServices.translationAdapters(store:store,executable:success.executable)
        let selection = try TranslationComparisonSelection(services)
        let request = TranslationComparisonRequest(text:"hello",sourceLanguage:"en",targetLanguage:"en")
        let log = StreamObservations()
        let terminal = await TranslationComparison.run(request,using:selection) { await log.append($0) }
        let events = await log.results()
        #expect(terminal.count == 2 && terminal.allSatisfy { !$0.isStreaming })
        for id in ["success","error"] {
            let mine = events.filter { $0.id == "bob.test.stream." + id }
            #expect(mine.allSatisfy { $0.request.id == request.id })
            let previews = mine.compactMap { if case let .streaming(p) = $0.outcome { return p }; return nil }
            #expect(previews.map(\.text) == ["hello " + id, "hello " + id + " two"])
            #expect(previews.last?.format == .markdown)
            let end = try #require(mine.last)
            if id == "success" {
                #expect(end.outcome == .translated(.init(text:"final success",detectedSourceLanguage:"en",reportedTargetLanguage:"en")))
            } else { #expect(end.outcome == .failed("service error")) }
        }
    }

    @Test func cancellingAfterVisiblePreviewReapsWorkerAndNeverDeliversAFinalValue() async throws {
        let fixture = try Fixture(kind:.translate,script:"""
            function supportLanguages(){return ['en']}
            function translate(q){q.onStream({toParagraphs:['visible']});while(true){}}
            """)
        defer { fixture.close() }
        let job = BobJob(service:try fixture.service(),inspect:false)
        let log = StreamObservations()
        let running = Task {
            try await BobPluginRunner.invoke(job,timeout:5,executable:fixture.executable) { await log.append(text:$0.text) }
        }
        let clock = ContinuousClock()
        let limit = clock.now + .seconds(3)
        while await log.snapshots().isEmpty && clock.now < limit { try await Task.sleep(for:.milliseconds(10)) }
        #expect(await log.snapshots() == ["visible"])
        let cancelStart = clock.now
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(cancelStart.duration(to:clock.now) < .seconds(2))
    }
}

extension BobPluginTests {
    @Test func appcastRechecksGrantsHashesAndManifestsBeforePreservingServiceSettings() async throws {
        let feed = URL(string:"https://updates.fixture.invalid/release.json")!
        let download = URL(string:"https://releases.fixture.invalid/plugin.bobplugin")!
        let mirror = URL(string:"https://assets.fixture.invalid/verified.bobplugin")!
        let js = "function supportLanguages(){return ['en']} function translate(q){q.onCompletion({result:{toParagraphs:['ok']}})}"
        let before = try Fixture(kind:.translate,script:js,version:"1.9",appcast:feed.absoluteString)
        let after = try Fixture(kind:.translate,script:js,version:"1.10",appcast:feed.absoluteString)
        defer { before.close(); after.close() }
        let vault=FixtureVault()
        let file=before.root.appendingPathComponent("state.json")
        let store=BobPluginStore(file:file,vault:vault)
        let base=try BobPluginArchive.read(before.file)
        try await store.installNew(base)
        try await store.configure(id:base.id,version:"1.9",enabled:true,options:["prefix":"kept","secret":"fixture-only"],
                                  hosts:["runtime.fixture.invalid"],rememberSecrets:true)
        func current() async throws -> BobService { try #require(try await store.list().first) }
        let originally = try await current()
        let cache=BobPrivateFiles(files:["cache":Data([13])])
        try await store.savePrivateFiles(cache,for:originally)
        let bytes=try Data(contentsOf:after.file)
        let hash=SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let rows:[[String:Any]]=["1.9","1.10","4.0"].map { v in
            var row:[String:Any]=["version":v,"desc":"Fixture notes","url":download.absoluteString,"sha256":hash]
            if v=="4.0" {row["minBobVersion"]="9.0"}
            return row
        }
        let manifest=try JSONSerialization.data(withJSONObject:["identifier":base.id,"versions":rows])
        BobUpdateFixtureProtocol.serve(feed,.init(status:200,data:manifest))
        BobUpdateFixtureProtocol.serve(download,.init(status:302,data:Data(),location:mirror.absoluteString))
        BobUpdateFixtureProtocol.serve(mirror,.init(status:200,data:bytes))
        let updates=BobPluginUpdates(protocols:[BobUpdateFixtureProtocol.self],executable:before.executable)
        await #expect(throws:BobUpdateHostRequired.self) { try await updates.check(originally) }
        #expect(BobUpdateFixtureProtocol.requested(feed).isEmpty)
        try await store.setUpdateHost(feed,allowed:true,for:originally)
        let checked=try await updates.check(current())
        let offer=try #require(checked)
        #expect(offer.release.version=="1.10")
        await #expect(throws:BobUpdateHostRequired.self) {try await updates.download(offer,current:current())}
        #expect(BobUpdateFixtureProtocol.requested(download).isEmpty)
        try await store.setUpdateHost(download,allowed:true,for:originally)
        await #expect(throws:BobUpdateHostRequired.self) {try await updates.download(offer,current:current())}
        #expect(BobUpdateFixtureProtocol.requested(mirror).isEmpty)
        try await store.setUpdateHost(mirror,allowed:true,for:originally)
        var bad=BobUpdateRelease(version:"1.10",desc:"Fixture",sha256:String(repeating:"0",count:64),url:download)
        await #expect(throws:BobPluginFailure.self) {
            try await updates.download(.init(installed:originally,feed:feed,release:bad),current:current())
        }
        bad=BobUpdateRelease(version:"1.11",desc:"Fixture",sha256:hash,url:download)
        await #expect(throws:BobPluginFailure.self) {
            try await updates.download(.init(installed:originally,feed:feed,release:bad),current:current())
        }
        #expect(try await current().package.info.version=="1.9")
        let review=try await updates.download(offer,current:current())
        #expect(review.source==mirror.absoluteString && review.changes.isEmpty)
        try await store.setUpdateHost(mirror,allowed:false,for:originally)
        await #expect(throws:BobPluginFailure.self) {try await store.apply(review,confirmScopeChanges:false)}
        try await store.setUpdateHost(mirror,allowed:true,for:originally)
        try await store.apply(review,confirmScopeChanges:false)
        let saved=try await current()
        #expect(saved.enabled && saved.package.info.version=="1.10" && saved.options==["prefix":"kept"])
        #expect(saved.hosts==["runtime.fixture.invalid"])
        #expect(saved.privateFiles?.files["cache"]==Data([13]))
        #expect(saved.credentialsAccount==originally.credentialsAccount && saved.installationID != originally.installationID)
        #expect(try await store.credentials(id:base.id,version:"1.10")==["secret":"fixture-only"])
        #expect(!String(decoding:try Data(contentsOf:file),as:UTF8.self).contains("fixture-only"))
        #expect(BobUpdateFixtureProtocol.requested(mirror).allSatisfy { $0.value(forHTTPHeaderField:"Cookie")==nil && $0.value(forHTTPHeaderField:"Authorization")==nil })
        await #expect(throws:BobPluginFailure.self) {try await store.apply(review,confirmScopeChanges:true)}
        #expect(try await updates.check(saved)==nil)
    }

    @Test func changedSecretClassificationAndFeedHostRequireConsentAndNeverExposeOldSecrets() async throws {
        let js="function supportLanguages(){return ['en']} function translate(){}"
        let first=try Fixture(kind:.translate,script:js,version:"1.0",appcast:"https://one.fixture.invalid/feed")
        let second=try Fixture(kind:.translate,script:js,version:"2.0",appcast:"https://two.fixture.invalid/feed",manifestOptions:[
            ["identifier":"secret","type":"text","title":"Now public","textConfig":["type":"visible"]],
            ["identifier":"prefix","type":"text","title":"Prefix","textConfig":["type":"visible"]],
            ["identifier":"token2","type":"text","title":"New credential"]])
        defer { first.close(); second.close() }
        let vault=FixtureVault(), state=first.root.appendingPathComponent("state.json")
        let store=BobPluginStore(file:state,vault:vault), old=try BobPluginArchive.read(first.file)
        try await store.installNew(old)
        try await store.configure(id:old.id,version:"1.0",enabled:true,options:["prefix":"kept","secret":"must-not-migrate"],hosts:[],rememberSecrets:true)
        let installed=try #require(try await store.list().first)
        let review=BobUpdateReview(installed:installed,package:try BobPluginArchive.read(second.file),source:"local package")
        #expect(review.changes.count==3)
        await #expect(throws:BobPluginFailure.self) {try await store.apply(review,confirmScopeChanges:false)}
        #expect(!vault.isEmpty)
        try await store.apply(review,confirmScopeChanges:true)
        let current=try #require(try await store.list().first)
        #expect(current.options==["prefix":"kept"])
        #expect(current.credentialsAccount==nil && current.hosts.isEmpty && (current.updateHosts ?? []).isEmpty)
        #expect(vault.isEmpty)
        #expect(!String(decoding:try Data(contentsOf:state),as:UTF8.self).contains("must-not-migrate"))
    }

    @Test func validationUsesSavedOptionsAndDeadlineHookReportsClampedDuration() async throws {
        let js="""
            function supportLanguages(){return ['en']}
            function pluginTimeoutInterval(){return Number($option.prefix)}
            function pluginValidate(done){
              $timer.schedule({interval:0.01,handler:()=>done($option.secret==='ok'?{result:true}:{result:false,error:{
                message:'missing token',troubleshootingLink:'https://fixture.invalid/help'}})});
            }
            function translate(q){q.onCompletion({result:{toParagraphs:['complete']}})}
            """
        let fixture=try Fixture(kind:.translate,script:js)
        defer {fixture.close()}
        let store=BobPluginStore(file:fixture.root.appendingPathComponent("hooks.json"),vault:FixtureVault())
        let pack=try BobPluginArchive.read(fixture.file)
        try await store.installNew(pack)
        let inspected=try await BobPluginRunner.invoke(.init(service:.init(package:pack),inspect:true),timeout:3,executable:fixture.executable)
        #expect(inspected.hasValidation==true && inspected.declaredTimeout==60)
        let negative=try await BobPluginRunner.invoke(store.validationJob(id:pack.id,version:"1.0"),timeout:2,executable:fixture.executable)
        #expect(negative.validation?.passed==false && negative.validation?.message=="missing token")
        #expect(negative.validation?.helpURL?.host=="fixture.invalid")
        try await store.configure(id:pack.id,version:"1.0",enabled:true,options:["secret":"ok","prefix":"120"],hosts:[])
        let positive=try await BobPluginRunner.invoke(store.validationJob(id:pack.id,version:"1.0"),timeout:2,executable:fixture.executable)
        #expect(positive.validation?.passed==true)
        let job=try await store.runnable(id:pack.id,kind:.translate)
        var deadline:Double?
        #expect(try BobPluginWorker.evaluate(job,onTimeout:{deadline=$0}).text=="complete")
        #expect(deadline==120)
        var clipped=job
        clipped.sessionOptions["prefix"]="999999"
        _=try BobPluginWorker.evaluate(clipped,onTimeout:{deadline=$0})
        #expect(deadline==300)
        #expect(BobValidation(passed:false,troubleshootingLink:"file:///some-path").helpURL==nil)
    }
}

extension BobPluginTests {
    @Test func actualWorkerDeclaresItsDeadlineAndOnlyDefaultCallersUseIt() async throws {
        let script = """
            function supportLanguages(){return ['en']}
            function pluginTimeoutInterval(){return 95}
            function translate(q){$timer.schedule({interval:0.3,handler:()=>q.onCompletion({result:{toParagraphs:['finished']}})})}
            """
        let fixture = try Fixture(kind: .translate, script: script)
        defer { fixture.close() }
        let job = BobJob(service: try fixture.service(), inspect: false)
        let payload = try JSONEncoder().encode(job)
        let folder = fixture.root.appendingPathComponent("worker")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = folder.appendingPathComponent("input"), output = folder.appendingPathComponent("output")
        try payload.write(to: input)
        try Data().write(to: output)
        let request = try FileHandle(forReadingFrom: input), response = try FileHandle(forWritingTo: output)
        defer { try? request.close(); try? response.close() }

        // Verify the real plugin hook independently of how long the executable takes to start.
        let child = try BobChildProcess.launch(executable: fixture.executable, input: request.fileDescriptor,
            output: response.fileDescriptor, progressDirectory: folder, reportsProgress: false)
        try #require(try await child.wait(timeout: 30) == 0)
        let marker = folder.appendingPathComponent("query-timeout")
        let declared = try #require(Double(try String(contentsOf: marker, encoding: .utf8)))
        #expect(declared == 95)
        #expect(try JSONDecoder().decode(BobReply.self, from: Data(contentsOf: output)).text == "finished")

        // The second worker cannot finish until it gets a request. Keep stdin open through the
        // first deadline check. Only accepting the real declaration lets it reach the next poll.
        let gate = Pipe()
        defer { try? gate.fileHandleForReading.close(); try? gate.fileHandleForWriting.close() }
        let gatedOutput = folder.appendingPathComponent("gated-output")
        try Data().write(to: gatedOutput)
        let gatedResponse = try FileHandle(forWritingTo: gatedOutput)
        defer { try? gatedResponse.close() }
        let gated = try BobChildProcess.launch(executable: fixture.executable, input: gate.fileHandleForReading.fileDescriptor,
            output: gatedResponse.fileDescriptor)
        var polls = 0
        var handoffError: Error?
        let result = try await gated.wait(timeout: 0, declaredTimeout: { declared }, poll: {
            polls += 1
            guard polls == 2 else { return }
            do { try gate.fileHandleForWriting.write(contentsOf: payload) } catch { handoffError = error }
            try? gate.fileHandleForWriting.close()
        })
        if let handoffError { throw handoffError }
        #expect(result == 0 && polls >= 2)
        #expect(try JSONDecoder().decode(BobReply.self, from: Data(contentsOf: gatedOutput)).text == "finished")

        // An explicit caller deadline still wins over the plugin's 95-second declaration.
        do {
            _ = try await BobPluginRunner.invoke(job, timeout: 0.07, executable: fixture.executable)
            Issue.record("The explicit deadline did not stop the worker.")
        } catch let failure as BobPluginFailure {
            #expect(failure.errorDescription == "Plugin timed out.")
        }
    }

    @Test func olderStoredManifestsKeepTheirAppcastAndMismatchedFeedCannotOfferARelease() async throws {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let released=try BobPluginArchive.read(root.appendingPathComponent("Fixtures/BobUniversal/universal-1.0.0.bobplugin"))
        #expect(released.feedURL?.host=="github.com")
        var json=try #require(try JSONSerialization.jsonObject(with:JSONEncoder().encode(released)) as? [String:Any])
        var oldInfo=try #require(json["info"] as? [String:Any])
        oldInfo.removeValue(forKey:"appcast");json["info"]=oldInfo
        let legacy=try JSONDecoder().decode(BobPluginPackage.self,from:JSONSerialization.data(withJSONObject:json))
        #expect(legacy.feedURL==released.feedURL)
        let url=try #require(legacy.feedURL)
        var service=BobService(package:legacy)
        service.updateHosts=["github.com"]
        BobUpdateFixtureProtocol.serve(url,.init(status:200,data:Data(#"{"identifier":"another.plugin","versions":[]}"#.utf8)))
        await #expect(throws:BobPluginFailure.self) {
            try await BobPluginUpdates(protocols:[BobUpdateFixtureProtocol.self]).check(service)
        }
        #expect(throws:BobPluginFailure.self){try BobPluginUpdates.validSource(URL(string:"http://github.com/download")!)}
        #expect(throws:BobPluginFailure.self){try BobPluginUpdates.validSource(URL(string:"https://user@github.com/download")!)}
    }
}
