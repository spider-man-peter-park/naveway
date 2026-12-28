import Foundation
import Network
import Testing
@testable import Naveway

/// All allowed requests in this suite are served in memory, including transport errors.
final class BobFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/timeout" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let bytes: Data
        let type: String
        switch url.path {
        case "/universal":
            bytes = Data(#"{"data":"Hallo"}"#.utf8)
            type = "application/json"
        case "/json":
            bytes = Data(#"{"value":"ok"}"#.utf8)
            type = "application/json"
        case "/echo":
            bytes = Data("fixture text".utf8)
            type = "text/plain; charset=utf-8"
        case let path where path.hasSuffix("/chat/completions"):
            bytes = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"Fixture translation"}}]}"#.utf8)
            type = "application/json"
        default:
            bytes = Data([0, 255, 65])
            type = "application/octet-stream"
        }
        let response = HTTPURLResponse(url: url, statusCode: url.path == "/rate-limit" ? 429 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type, "Content-Length": String(bytes.count), "X-Fixture": "yes"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct BobHTTPTransportTests {
    private func serviceJob(id: String = "fixture.route", inspect: Bool = false) -> BobJob {
        let info = BobPluginManifest(identifier: id, name: "Route", version: "1.0", category: .translate,
                                     options: nil, minBobVersion: nil)
        let script = """
        function supportLanguages() { return ["en", "de"]; }
        function translate(query) {
            const exposed = JSON.stringify(query).includes(["router", "invalid"].join("."));
            query.onCompletion({result:{toParagraphs:[exposed ? "leaked" : "private"]}});
        }
        """
        let package = BobPluginPackage(info: info, scripts: ["main.js": script])
        return BobJob(service: BobService(package: package, enabled: true), inspect: inspect)
    }

    @Test func serviceRoutesNormalizeHostsAndBoundPorts() throws {
        let http = try #require(TranslationServiceProxy(kind: .http, host: " Router.Invalid ", port: " 8080 "))
        #expect(http.host == "router.invalid" && http.port == 8080)
        #expect(http.address == "HTTP CONNECT · router.invalid:8080")
        for host in ["[::1]", "::1"] {
            #expect(TranslationServiceProxy(kind: .socks, host: host, port: "65535")?.address == "SOCKS5 · [::1]:65535")
        }
        #expect(TranslationServiceProxy(kind: .http, host: "127.0.0.1", port: "1")?.host == "127.0.0.1")
        for port in ["0", "+1", "-1", "65536", "000001", "8 080", "8080/path", "８０", ""] {
            #expect(TranslationServiceProxy(kind: .http, host: "localhost", port: port) == nil)
        }
    }

    @Test func serviceRoutesRejectCredentialsSchemesPathsAndAmbiguousAddresses() {
        for host in ["", "host:80", "http://host", "user:pass@router", "a:b:c", "a..b", "localhost/path",
                     "local host", "host\u{0}.invalid", ".invalid", "-proxy.test", "proxy-.test", "[::1]:80",
                     "[host]", "fe80::1%en0", "127.1", "127.0.0.256", "0177.0.0.1", "0x7f000001", "2130706433",
                     "host#data", "host?token", "proxy\\test", String(repeating: "a", count: 64) + ".test"] {
            #expect(TranslationServiceProxy(kind: .socks, host: host, port: "1080") == nil, "Accepted \(host)")
        }
    }

    @Test func serviceRoutesDisableConnectionFailoverForBothProtocols() throws {
        for kind in TranslationServiceProxy.Kind.allCases {
            let proxy = try #require(TranslationServiceProxy(kind: kind, host: "localhost", port: "8080"))
            let session = URLSessionConfiguration.ephemeral
            proxy.apply(to: session)
            #expect(session.proxyConfigurations.count == 1)
            #expect(session.proxyConfigurations.first?.allowFailover == false)
            #expect(session.proxyConfigurations.first?.excludedDomains.isEmpty == true)
        }
    }

    @Test func serviceRouteStaysOnThisMacAndCanReturnToSystemSettings() throws {
        let name = "naveway.route." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(try TranslationServiceProxy.current(in: defaults) == nil)
        let proxy = try #require(TranslationServiceProxy(kind: .socks, host: "router.invalid", port: "1080"))
        try TranslationServiceProxy.save(proxy, in: defaults)
        #expect(try TranslationServiceProxy.current(in: defaults) == proxy)
        let profile = TranslationSettingsProfile.capture(from: defaults)
        #expect(profile.values[TranslationServiceProxy.key] == nil)
        let forged = TranslationSettingsProfile(values: [TranslationServiceProxy.key: .useDefault])
        #expect(throws: SettingsBackupError.invalidContents) { try forged.validate() }
        try TranslationServiceProxy.save(nil, in: defaults)
        #expect(defaults.object(forKey: TranslationServiceProxy.key) == nil)
    }

    @Test func corruptServiceRoutesBlockRemoteJobsWithoutChangingTheSavedValue() throws {
        let name = "naveway.route." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for data in [Data(), Data(repeating: 0, count: 1025),
                     Data(#"{"kind":"HTTP CONNECT","host":"http://router","port":80}"#.utf8),
                     Data(#"{"kind":"SOCKS5","host":"router.invalid","port":0}"#.utf8)] {
            defaults.set(data, forKey: TranslationServiceProxy.key)
            #expect(throws: BobPluginFailure.self) { try BobWorkerInput(serviceJob(), defaults: defaults) }
            #expect(defaults.data(forKey: TranslationServiceProxy.key) == data)
        }
        defaults.set("invalid", forKey: TranslationServiceProxy.key)
        #expect(throws: BobPluginFailure.self) { try TranslationServiceProxy.current(in: defaults) }
    }

    @Test func localModelsAndInspectionAreIndependentOfServiceRouting() throws {
        let name = "naveway.route." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("invalid", forKey: TranslationServiceProxy.key)
        for server in BobLocalModelServer.allCases {
            #expect(try BobWorkerInput(serviceJob(id: server.serviceID), defaults: defaults).proxy == nil)
        }
        #expect(try BobWorkerInput(serviceJob(inspect: true), defaults: defaults).proxy == nil)
    }

    @Test func workerReceivesServiceRouteWithoutAddingItToJavaScriptInput() throws {
        let name = "naveway.route." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let proxy = try #require(TranslationServiceProxy(kind: .http, host: "router.invalid", port: "8080"))
        try TranslationServiceProxy.save(proxy, in: defaults)
        let data = try JSONEncoder().encode(BobWorkerInput(serviceJob(), defaults: defaults))
        let input = try JSONDecoder().decode(BobWorkerInput.self, from: data)
        #expect(input.proxy == proxy)
        let exposed = try JSONEncoder().encode(input.job)
        #expect(!String(decoding: exposed, as: UTF8.self).contains("router.invalid"))
        let legacy = try JSONDecoder().decode(BobWorkerInput.self, from: exposed)
        #expect(legacy.proxy == nil && legacy.job.service.id == "fixture.route")
        let result = try BobPluginWorker.evaluate(input.job, serviceProxy: input.proxy)
        #expect(result.text == "private")
    }

    @Test func configuringAServiceRouteDoesNotAuthorizeMoreDestinations() throws {
        let proxy = try #require(TranslationServiceProxy(kind: .http, host: "router.invalid", port: "8080"))
        let client = BobPluginHTTP(hosts: ["fixture.invalid"], protocols: [BobFixtureURLProtocol.self], serviceProxy: proxy)
        let denied = client.request(#"{"url":"https://router.invalid/echo"}"#)
        let rejection = try #require(try JSONSerialization.jsonObject(with: Data(denied.utf8)) as? [String: Any])
        #expect(rejection["error"] != nil && rejection["response"] == nil)
        let allowed = client.request(#"{"url":"https://fixture.invalid/echo"}"#)
        let response = try #require(try JSONSerialization.jsonObject(with: Data(allowed.utf8)) as? [String: Any])
        let encoded = try #require(response["base64"] as? String)
        #expect(Data(base64Encoded: encoded) == Data("fixture text".utf8))
    }

    @Test func encodesRequestsWithOnlyExplicitHostAndBoundedTimeout() throws {
        let destination = "https://fixture.invalid/path"
        let hosts: Set<String> = ["fixture.invalid"]
        let fields = ["q":"a& +", "lang":"猫"]
        let encoded = try BobHTTPRequest.make(["url":destination, "method":"POST","body":fields,"timeout":45,
                                              "header":["Cookie":"ignore","X-Test":"ok"]], hosts: hosts)
        #expect(encoded.timeoutInterval == 30)
        #expect(encoded.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(encoded.value(forHTTPHeaderField: "X-Test") == "ok")
        #expect(encoded.value(forHTTPHeaderField:"Content-Type") == "application/x-www-form-urlencoded")
        let form = String(decoding: try #require(encoded.httpBody), as: UTF8.self)
        #expect(form.contains("q=a%26%20%2B"))
        let query = try BobHTTPRequest.make(["url":destination+"?keep=1", "body":fields], hosts:hosts)
        let queryURL = try #require(query.url)
        let params = try #require(URLComponents(url: queryURL, resolvingAgainstBaseURL:false)?.queryItems)
        #expect(params.contains(URLQueryItem(name:"keep",value:"1")))
        #expect(params.contains(URLQueryItem(name:"q",value:"a& +")))
        let json = try BobHTTPRequest.make(["url":destination,"method":"POST","header":["Content-Type":"application/json"],"body":fields],hosts:hosts)
        #expect(try JSONSerialization.jsonObject(with: try #require(json.httpBody)) as? [String:String] == fields)
        let binary = Data([0,255,65])
        let raw = try BobHTTPRequest.make(["url":destination,"method":"POST","bodyBase64":binary.base64EncodedString()],hosts:hosts)
        #expect(raw.httpBody == binary)
        let multipart = try BobHTTPRequest.make(["url":destination,"method":"POST","body":["lang":"en"],"files":[
            ["name":"image", "filename":"fixture.png", "data":binary.base64EncodedString(), "content-type":"image/png"]]],hosts:hosts)
        #expect(multipart.value(forHTTPHeaderField:"Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let body = try #require(multipart.httpBody)
        #expect(body.range(of:binary) != nil)
        #expect(body.range(of:Data("name=\"lang\"\r\n\r\nen".utf8)) != nil)
        for forbidden in ["http://fixture.invalid/x","https://other.fixture.invalid/","https://fixture.invalid:8443/x","https://user@fixture.invalid/"] {
            #expect(throws: BobPluginFailure.self) { try BobHTTPRequest.make(["url":forbidden],hosts:hosts) }
        }
        #expect(throws: BobPluginFailure.self) { try BobHTTPRequest.make(["url":destination],hosts:[]) }
        #expect(throws: BobPluginFailure.self) { try BobHTTPRequest.make(["url":destination,"timeout":0],hosts:hosts) }
    }
}

extension BobHTTPTransportTests {
    @Test func unchangedUniversalReleaseTranslatesAndReportsUpstreamRateLimitOffline() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/BobUniversal/universal-1.0.0.bobplugin")
        let package = try BobPluginArchive.read(fixture)
        #expect(package.id == "me.missuo.bobplugin.universal")
        #expect(package.info.version == "1.0.0")
        var service = BobService(package:package, enabled:true)
        service.hosts = ["fixture.invalid"]
        func call(_ route: String) throws -> BobReply {
            var job = BobJob(service:service, inspect:false)
            job.text = "Hello"
            job.from = "en"; job.to = "de"; job.detectFrom = "en"
            job.sessionOptions["url"] = "https://fixture.invalid/" + route
            return try BobPluginWorker.evaluate(job, protocols:[BobFixtureURLProtocol.self])
        }
        let success = try call("universal")
        #expect(success.error == nil)
        #expect(success.text == "Hallo")
        #expect(success.sourceLanguage == "en")
        #expect(success.targetLanguage == "de")
        #expect(try call("rate-limit").error == "Too many requests")
    }
}
