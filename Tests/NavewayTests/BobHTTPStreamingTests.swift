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
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"text/event-stream","X-Content-Type-Options":"nosniff", "Content-Length":"65540"])!
        client.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client.urlProtocol(self,didLoad:Data(repeating:32,count:65_536) + Data([0x41,0xE7]))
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

struct BobHTTPStreamingTests {
    @Test func pluginReceivesIncrementalUnicodeAndExactRawBytesBeforeFinalMetadata() throws {
        let fixture = """
            function supportLanguages() {return ['en']}
            async function translate(q) {
              const bytes = $data.fromByteArray([]); let text = '';
              const final = await $http.streamRequest({url:'https://fixture.invalid/chunked', timeout:4, streamHandler:chunk=>{
                bytes.appendData(chunk.rawData); text += chunk.text.trimStart();
                q.onStream({from:'en',to:'en',content:{text,format:'plain'}});
              }});
              if ('data' in final || 'rawData' in final) throw Error('unexpected buffered body');
              q.onCompletion({result:{content:{text:text+' '+bytes.subData(bytes.length-4,bytes.length).toHex()+' '+bytes.length+' '+final.response.statusCode}}});
            }
            """
        let info = BobPluginManifest(identifier:"test.stream",name:"Stream",version:"1.0",category:.translate,options:nil,minBobVersion:nil)
        var service = BobService(package:.init(info:info,scripts:["main.js":fixture]),enabled:true)
        service.hosts = ["fixture.invalid"]
        var previews = [String]()
        let reply = try BobPluginWorker.evaluate(.init(service:service,inspect:false),protocols:[GatedStream.self]) { payload in
            previews.append(payload.text)
            if payload.text == "A" { GatedStream.firstPreview.signal() }
        }
        #expect(reply.error == nil)
        #expect(previews == ["A","A猫"])
        #expect(reply.text == "A猫 41e78cab 65540 200")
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
