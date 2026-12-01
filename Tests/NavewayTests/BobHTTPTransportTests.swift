import Foundation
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
