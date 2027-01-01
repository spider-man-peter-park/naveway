import Foundation
import Testing
@testable import Naveway

private final class GatedStream: URLProtocol, @unchecked Sendable {
    static let firstPreview = DispatchSemaphore(value: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"text/event-stream","X-Content-Type-Options":"nosniff", "Content-Length":"4"])!
        client.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client.urlProtocol(self,didLoad:Data([0x41,0xE7]))
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            // The server cannot finish until the plugin has actually displayed its first chunk.
            guard Self.firstPreview.wait(timeout:.now()+3) == .success else {
                client.urlProtocol(self,didFailWithError:URLError(.timedOut)); return
            }
            client.urlProtocol(self,didLoad:Data([0x8C,0xAB]))
            client.urlProtocolDidFinishLoading(self)
        }
    }
}

private final class StreamEnding: URLProtocol, @unchecked Sendable {
    static let invalid = Data("data: lost ".utf8) + Data([0xff, 10, 10])
    static let truncated = Data("data: partial ".utf8) + Data([0xf0, 0x9f, 0x90])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let mime = url.path == "/binary" ? "application/octet-stream" :
            url.path.hasPrefix("/plain-") ? "text/plain" : "text/event-stream; charset=utf-8"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime, "X-Content-Type-Options": "nosniff"])!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        switch url.path {
        case "/invalid", "/plain-invalid":
            client.urlProtocol(self, didLoad: Self.invalid)
            client.urlProtocol(self, didLoad: Data("data: [DONE]\n\n".utf8))
        case "/truncated", "/plain-truncated":
            client.urlProtocol(self, didLoad: Self.truncated)
        case "/binary":
            client.urlProtocol(self, didLoad: Self.invalid + Self.truncated)
        default:
            client.urlProtocol(self, didLoad: Data("data: finished\n\n".utf8))
        }
        client.urlProtocolDidFinishLoading(self)
    }
}

struct BobHTTPStreamingTests {
    @Test func pluginReceivesIncrementalUnicodeAndExactRawBytesBeforeFinalMetadata() throws {
        let fixture = """
            function supportLanguages() {return ['en']}
            async function translate(q) {
              const bytes = $data.fromByteArray([]); let text = '';
              const final = await $http.streamRequest({url:'https://fixture.invalid/chunked', timeout:4, streamHandler:chunk=>{
                bytes.appendData(chunk.rawData); text += chunk.text;
                q.onStream({from:'en',to:'en',content:{text,format:'plain'}});
              }});
              if ('data' in final || 'rawData' in final) throw Error('unexpected buffered body');
              q.onCompletion({result:{content:{text:text+' '+bytes.toHex()+' '+final.response.statusCode}}});
            }
            """
        let info = BobPluginManifest(identifier:"test.stream",name:"Stream",version:"1.0",category:.translate,options:nil,minBobVersion:nil)
        var service = BobService(package:.init(info:info,scripts:["main.js":fixture]),enabled:true)
        service.hosts = ["fixture.invalid"]
        var previews = [String]()
        let reply = try BobPluginWorker.evaluate(.init(service: service, inspect: false), protocols: [GatedStream.self], onProgress: { payload in
            previews.append(payload.text)
            if payload.text == "A" { GatedStream.firstPreview.signal() }
        })
        #expect(reply.error == nil)
        #expect(previews == ["A","A猫"])
        #expect(reply.text == "A猫 41e78cab 200")
    }

    @Test func malformedEventStreamsCannotReportSuccessWhileBinaryStreamsKeepRawBytes() throws {
        let client = BobPluginHTTP(hosts: ["fixture.invalid"], protocols: [StreamEnding.self])
        for path in ["invalid", "truncated", "binary", "valid"] {
            var bytes = Data()
            let reply = client.request(#"{"url":"https://fixture.invalid/\#(path)"}"#, onChunk: { chunk, _ in
                bytes.append(chunk)
                return true
            })
            let value = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
            switch path {
            case "invalid", "truncated":
                let issue = value["error"] as? [String: Any]
                #expect((issue?["message"] as? String)?.contains("UTF-8") == true)
                #expect(value["response"] == nil)
            case "binary":
                #expect(value["response"] != nil && value["error"] == nil)
                #expect(bytes == StreamEnding.invalid + StreamEnding.truncated)
            default:
                #expect(value["response"] != nil && value["error"] == nil)
                #expect(bytes == Data("data: finished\n\n".utf8))
            }
        }
    }

    @Test func requestedEventStreamsRejectLostBytesEvenWhenMislabeledAsPlainText() throws {
        let client = BobPluginHTTP(hosts: ["fixture.invalid"], protocols: [StreamEnding.self])
        for path in ["plain-invalid", "plain-truncated", "plain-valid"] {
            let request = #"{"url":"https://fixture.invalid/\#(path)","header":{"accept":"Text/Event-Stream"}}"#
            let reply = client.request(request, onChunk: { _, _ in true })
            let value = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
            if path == "plain-valid" {
                #expect(value["response"] != nil && value["error"] == nil)
            } else {
                let issue = value["error"] as? [String: Any]
                #expect((issue?["message"] as? String)?.contains("UTF-8") == true)
                #expect(value["response"] == nil)
            }
        }
    }

    @Test func cancellationDuringTheFinalPreviewSuppressesSuccess() throws {
        var cancelled = false
        let client = BobPluginHTTP(hosts: ["fixture.invalid"], protocols: [StreamEnding.self])
        let reply = client.request(#"{"url":"https://fixture.invalid/valid"}"#, cancelled: { cancelled }) { _, _ in
            cancelled = true
            return true
        }
        let value = try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        let issue = value["error"] as? [String: Any]
        #expect(cancelled)
        #expect(issue?["code"] as? Int == NSURLErrorCancelled)
        #expect(value["response"] == nil)
    }

    @Test func deniedStreamsAndMultipartReportErrorsWithoutReceivingData() throws {
        let fixture = """
            function supportLanguages(){return ['en']}
            function translate(q){
              let chunks=0, denied;
              $http.streamRequest({url:'https://unapproved.invalid',streamHandler:()=>chunks++,handler:r=>{denied=r.error.message}});
              let multipart; try {
                $http.streamRequest({url:'https://unapproved.invalid',files:[{name:'a',filename:'a',data:$data.fromUTF8('a')}]});
              } catch(e) {multipart=e.message}
              q.onCompletion({result:{toParagraphs:[String(chunks)+' '+denied+' '+multipart]}});
            }
            """
        let info = BobPluginManifest(identifier:"test.no-stream",name:"Denied",version:"1.0",category:.translate,options:nil,minBobVersion:nil)
        let service = BobService(package:.init(info:info,scripts:["main.js":fixture]),enabled:true)
        let reply = try BobPluginWorker.evaluate(.init(service:service,inspect:false),protocols:[GatedStream.self])
        #expect(reply.text?.hasPrefix("0 ") == true)
        #expect(reply.text?.contains("HTTPS permission") == true)
        #expect(reply.text?.contains("multipart") == true)
    }
}
