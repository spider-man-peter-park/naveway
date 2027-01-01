import Foundation
import Network
import Testing
@testable import Naveway

struct BobEventLifecycleTests {
    private func job(_ script: String, hosts: [String] = []) -> BobJob {
        let info = BobPluginManifest(identifier:"test.events",name:"Events",version:"1.0",category:.translate,options:nil,minBobVersion:nil)
        var service = BobService(package:.init(info:info,scripts:["main.js":script]),enabled:true)
        service.hosts = hosts
        return BobJob(service:service,inspect:false)
    }

    @Test func timersRepeatInvalidateAndSignalsDisposeWithoutDeliveringAfterCompletion() throws {
        let plugin = job("""
            function supportLanguages(){return ['en']}
            function translate(q){
              const values=[], s=$signal.new();
              const removed=s.subscribe(()=>values.push('removed')); removed.dispose();
              s.subscribe(v=>values.push(v.n)); s.send({n:'once'}); s.removeAllSubscriber(); s.send({n:'late'});
              const cancelled=$timer.schedule({interval:0.01,handler:()=>values.push('invalid')});
              $timer.invalidate(cancelled);
              let ticks=0; const repeating=$timer.schedule({interval:0.01,repeats:true,handler:()=>{
                if (++ticks!==2) return;
                $timer.invalidate(repeating);
                // Give the invalidated timer another turn, even when the host delayed the first tick.
                $timer.schedule({interval:0.02,handler:()=>{
                  values.push(ticks);
                  q.onCompletion({result:{toParagraphs:[values.join(',')]}});
                }});
              }});
            }
            """)
        let deadline = ContinuousClock.now + .seconds(3)
        let reply = try BobPluginWorker.evaluate(plugin, cancelled: { ContinuousClock.now >= deadline })
        #expect(reply.text == "once,2")
    }

    @Test func pluginCanReadTheDocumentedOSAndModelFields() throws {
        let plugin = job("""
            function supportLanguages(){return ['en']}
            function translate(q){q.onCompletion({result:{toParagraphs:[$env.macOSVersion+'|'+($env.macModel||'')]}})}
            """)
        let value = try #require(try BobPluginWorker.evaluate(plugin).text)
        let parts = value.components(separatedBy:"|")
        #expect(parts.first?.hasPrefix("macOS ") == true)
        #expect(parts.count == 2 && !parts[1].isEmpty)
    }

    @Test func hostCancellationEmitsQuerySignalAndDropsOutstandingTimers() throws {
        let plugin = job("""
            function supportLanguages(){return ['en']}
            function translate(q){
              q.cancelSignal.subscribe(()=>q.onStream({toParagraphs:['cancelled']}));
              $timer.schedule({interval:10,handler:()=>q.onCompletion({result:{toParagraphs:['too late']}})});
            }
            """)
        let stop = ContinuousClock.now + .milliseconds(60)
        var events: [String] = []
        #expect(throws: CancellationError.self) {
            try BobPluginWorker.evaluate(plugin, cancelled: { ContinuousClock.now >= stop }, onProgress: { events.append($0.text) })
        }
        #expect(events == ["cancelled"])
    }

    @Test func pluginTimerCanCancelAnOngoingHTTPRequest() throws {
        let plugin = job("""
            function supportLanguages(){return ['en']}
            async function translate(q){
              const signal=$signal.new();
              $timer.schedule({interval:0.03,handler:()=>signal.send()});
              try {await $http.request({url:'https://fixture.invalid/wait',timeout:2,cancelSignal:signal})}
              catch(e){q.onCompletion({result:{toParagraphs:['code '+e.code]}})}
            }
            """,hosts:["fixture.invalid"])
        let reply = try BobPluginWorker.evaluate(plugin,protocols:[PendingHTTP.self])
        #expect(reply.text == "code -999")
    }

    @Test func websocketDomainTLSOptionsAndEntryLimitsAreCheckedBeforeConnecting() throws {
        let fixture = try LocalWebSocketPeer()
        defer { fixture.stop() }
        let plugin = job("""
            function supportLanguages(){return ['en']}
            function translate(q){
              const errors=[];
              for(const o of [{url:'ws://fixture.invalid/'},{url:'wss://other.invalid/'},{url:'wss://fixture.invalid:843/'},
                               {url:'wss://fixture.invalid/',allowSelfSignedSSLCertificates:true}]){
                const s=$websocket.new(o); s.listenError((_,e)=>errors.push(e.message));s.open();
              }
              q.onCompletion({result:{toParagraphs:[errors.join('|')]}});
            }
            """,hosts:["fixture.invalid"])
        let reply = try BobPluginWorker.evaluate(plugin,socketConnect:fixture.connect)
        let errors = try #require(reply.text).components(separatedBy:"|")
        #expect(errors.filter { $0.contains("WSS permission") }.count == 3)
        #expect(errors.last?.contains("system-trusted") == true)
        #expect(fixture.accepted == 0)
    }

    @Test func realLoopbackWebSocketExchangesTextBinaryAndPongBeforeClosing() throws {
        let fixture = try LocalWebSocketPeer()
        defer { fixture.stop() }
        let plugin = job("""
            function supportLanguages(){return ['en']}
            function translate(q){
              const s=$websocket.new({url:'wss://fixture.invalid/echo',timeoutInterval:3});
              let text=false, binary=false, pong=false, serverPing=false, serverAck=false, oversized=false;
              function check(){ if(text && binary && pong && serverPing && serverAck && oversized && s.readyState===1) s.close({code:1000}); }
              s.listenError((_,e)=>q.onCompletion({error:{message:e.message}}));
              s.listenOpen(()=>{
                try{s.ping($data.fromByteArray(new Uint8Array(126)))}catch(e){oversized=e.message.includes('limit')}
                s.sendString('héllo');s.sendString('ask-for-ping');s.sendData($data.fromByteArray([0,255]));s.ping($data.fromUTF8('ping'));
              });
              s.listenReceiveString((_,v)=>{if(v==='héllo')text=true;if(v==='server-pong')serverAck=true;check()});
              s.listenReceiveData((_,v)=>{binary=v.toHex()==='00ff';check()});
              s.listenReceivePing((_,v)=>{serverPing=v.toUTF8()==='server';s.pong(v);check()});
              s.listenReceivePong((_,v)=>{pong=v.toUTF8()==='ping';check()});
              s.listenClose((_,code)=>q.onCompletion({result:{toParagraphs:[[text,binary,pong,serverPing,serverAck,oversized,code,s.readyState].join('|')]}}));
              s.open();
            }
            """,hosts:["fixture.invalid"])
        let reply = try BobPluginWorker.evaluate(plugin,socketConnect:fixture.connect)
        #expect(reply.error == nil)
        #expect(reply.text == "true|true|true|true|true|true|1000|3")
        #expect(fixture.accepted == 1)
    }

    @Test func socketDeadlineClosesAnUnresponsiveLoopbackPeer() throws {
        let fixture = try LocalWebSocketPeer()
        defer { fixture.stop() }
        let plugin = job("""
            function supportLanguages(){return ['en']}
            function translate(q){
              const s=$websocket.new({url:'wss://fixture.invalid/idle',timeoutInterval:0.1});
              let error;
              s.listenError((_,e)=>{error=e.message});
              s.listenClose((_,code)=>q.onCompletion({result:{toParagraphs:[error+' '+code]}}));
              s.open();
            }
            """,hosts:["fixture.invalid"])
        #expect(try BobPluginWorker.evaluate(plugin,socketConnect:fixture.connect).text == "WebSocket timed out. 1006")
    }
}

private final class PendingHTTP: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest)->Bool { true }
    override class func canonicalRequest(for request: URLRequest)->URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

/// The grant and scheme checks run first. Only the native test transport can map
/// the authorized endpoint to this ephemeral, loopback-only plaintext echo peer.
private final class LocalWebSocketPeer: @unchecked Sendable {
    private let queue = DispatchQueue(label:"naveway.tests.websocket")
    private let listener: NWListener
    private var clients: [NWConnection] = []
    var accepted: Int { queue.sync { clients.count } }

    init() throws {
        let settings = NWProtocolWebSocket.Options()
        settings.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        parameters.defaultProtocolStack.applicationProtocols.insert(settings,at:0)
        listener = try NWListener(using:parameters)
        let ready = DispatchSemaphore(value:0)
        listener.stateUpdateHandler = { state in
            switch state { case .ready, .failed: ready.signal(); default: break }
        }
        listener.newConnectionHandler = { [weak self] client in
            guard let self else { client.cancel(); return }
            clients.append(client)
            client.stateUpdateHandler = { [weak self, weak client] state in
                if case .ready = state, let client { self?.echo(client) }
            }
            client.start(queue:queue)
        }
        listener.start(queue:queue)
        guard ready.wait(timeout:.now()+3) == .success, listener.port != nil else {
            listener.cancel()
            throw BobPluginFailure("Could not start the local WebSocket fixture.")
        }
    }

    func connect(_ ignored: URL, _ settings: NWProtocolWebSocket.Options) -> NWConnection {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(settings,at:0)
        return NWConnection(to:.url(URL(string:"ws://127.0.0.1:" + String(listener.port!.rawValue) + "/echo")!),using:parameters)
    }

    private func echo(_ client:NWConnection) {
        client.receiveMessage { [weak self, weak client] data, ctx, _, error in
            guard let self, let client, error == nil,
                  let meta = ctx?.protocolMetadata(definition:NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata else { return }
            if meta.opcode == .close { client.cancel(); return }
            if meta.opcode == .text, data == Data("ask-for-ping".utf8) {
                let ping = NWProtocolWebSocket.Metadata(opcode:.ping)
                ping.setPongHandler(queue) { [weak client] error in
                    guard let client, error == nil else { return }
                    let ack = NWConnection.ContentContext(identifier:"ack",metadata:[NWProtocolWebSocket.Metadata(opcode:.text)])
                    client.send(content:Data("server-pong".utf8),contentContext:ack,isComplete:true,completion:.idempotent)
                }
                let message = NWConnection.ContentContext(identifier:"server-ping",metadata:[ping])
                client.send(content:Data("server".utf8),contentContext:message,isComplete:true,completion:.idempotent)
            } else if meta.opcode == .text || meta.opcode == .binary {
                let reply = NWConnection.ContentContext(identifier:"echo",metadata:[NWProtocolWebSocket.Metadata(opcode:meta.opcode)])
                client.send(content:data,contentContext:reply,isComplete:true,completion:.idempotent)
            }
            echo(client)
        }
    }

    func stop() {
        queue.sync {
            listener.cancel()
            for client in clients { client.cancel() }
            clients.removeAll()
        }
    }
}
