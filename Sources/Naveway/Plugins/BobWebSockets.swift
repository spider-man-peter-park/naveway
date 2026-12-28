import Foundation
import Network

/// One instance per evaluated package. Only serialized events cross into JavaScriptCore.
final class BobWebSockets: @unchecked Sendable {
    typealias Connect = (URL, NWProtocolWebSocket.Options) -> NWConnection
    private final class Session {
        let connection: NWConnection
        var total = 0
        var frames = 0
        var pendingSends = 0
        var open = false
        init(_ connection: NWConnection) { self.connection = connection }
    }
    private static let frameLimit = 1024 * 1024
    private let hosts: Set<String>
    private let connect: Connect
    private let queue = DispatchQueue(label:"naveway.bob.websocket")
    private var sessions: [Int:Session] = [:]
    private var events: [[String:Any]] = []
    private var queuedBytes = 0

    init(hosts: [String], connect: Connect? = nil, serviceProxy: TranslationServiceProxy? = nil) {
        self.hosts = Set(hosts)
        self.connect = connect ?? { url, options in
            let parameters = NWParameters(tls:NWProtocolTLS.Options(),tcp:NWProtocolTCP.Options())
            serviceProxy?.apply(to: parameters)
            parameters.defaultProtocolStack.applicationProtocols.insert(options,at:0)
            return NWConnection(to:.url(url),using:parameters)
        }
    }

    func shutdown() {
        queue.sync {
            for session in sessions.values { session.connection.cancel() }
            sessions.removeAll()
            events.removeAll()
            queuedBytes = 0
        }
    }

    func command(_ json: String) -> String {
        queue.sync {
            do {
                guard json.utf8.count <= 2 * Self.frameLimit,
                      let call = try JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any],
                      let op = call["op"] as? String else { throw BobPluginFailure("Invalid WebSocket command.") }
                if op == "poll" {
                    defer { events.removeAll(keepingCapacity:true); queuedBytes = 0 }
                    return encode(["events":events])
                }
                guard let id = call["id"] as? Int, (1...32).contains(id) else { throw BobPluginFailure("Invalid WebSocket.") }
                switch op {
                case "open": try open(id, options:call["options"] as? [String:Any] ?? [:])
                case "send": try send(id, type:call["type"] as? String ?? "", value:call["value"] as? String ?? "")
                case "close":
                    guard let session = sessions[id] else { break }
                    guard let number = call["code"] as? Int, let raw = UInt16(exactly:number),
                          raw == 1000 || (3000...4999).contains(raw) else { throw BobPluginFailure("Invalid WebSocket close code.") }
                    let metadata = NWProtocolWebSocket.Metadata(opcode:.close)
                    metadata.closeCode = try .init(rawValue:raw)
                    session.open = false
                    write(nil, metadata:metadata, on:session) { [weak self, weak session] _ in
                        guard let self, let session, sessions[id] === session else { return }
                        close(id,code:number,reason:"")
                    }
                default: throw BobPluginFailure("Unknown WebSocket command.")
                }
                return "{}"
            } catch { return encode(["error":error.localizedDescription]) }
        }
    }

    private func open(_ id: Int, options: [String:Any]) throws {
        guard sessions[id] == nil, sessions.count < 4 else { throw BobPluginFailure("At most four WebSockets can be open per request.") }
        let url = try BobHTTPRequest.destination(options["url"], scheme:"wss", hosts:hosts)
        guard options["allowSelfSignedSSLCertificates"] as? Bool != true else {
            throw BobPluginFailure("WebSockets require a system-trusted TLS certificate.")
        }
        let interval = (options["timeoutInterval"] as? NSNumber)?.doubleValue ?? 60
        guard interval.isFinite, interval > 0 else { throw BobPluginFailure("Invalid WebSocket timeout.") }
        var request = URLRequest(url:url)
        let headersValue = options["header"] ?? [String:String]()
        guard let requestedHeaders = headersValue as? [String:String], requestedHeaders.count <= 64,
              requestedHeaders.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 8192 else {
            throw BobPluginFailure("Invalid or oversized WebSocket headers.")
        }
        try BobHTTPRequest.setHeaders(requestedHeaders, on:&request)
        let settings = NWProtocolWebSocket.Options()
        settings.maximumMessageSize = Self.frameLimit
        settings.autoReplyPing = false
        var headers: [(name:String,value:String)] = []
        for (key,value) in request.allHTTPHeaderFields ?? [:] {
            if key.lowercased() == "sec-websocket-protocol" {
                settings.setSubprotocols(value.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) })
            } else if !key.lowercased().hasPrefix("sec-websocket-"), key.lowercased() != "upgrade" {
                headers.append((key,value))
            }
        }
        settings.setAdditionalHeaders(headers)
        let session = Session(connect(url,settings))
        sessions[id] = session
        session.connection.stateUpdateHandler = { [weak self, weak session] state in
            guard let self, let session, sessions[id] === session else { return }
            switch state {
            case .ready:
                session.open = true
                post(id,type:"Open")
                receive(id,session)
            case .failed(let error): fail(id,error.localizedDescription)
            case .cancelled: close(id,code:1006,reason:"Connection closed.")
            default: break
            }
        }
        queue.asyncAfter(deadline:.now()+min(60,max(0.05,interval))) { [weak self, weak session] in
            guard let self, let session, sessions[id] === session else { return }
            fail(id,"WebSocket timed out.")
        }
        session.connection.start(queue:queue)
    }

    private func receive(_ id: Int, _ session: Session) {
        session.connection.receiveMessage { [weak self, weak session] bytes, context, _, error in
            guard let self, let session, sessions[id] === session else { return }
            guard let meta = context?.protocolMetadata(definition:NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata else {
                fail(id,error?.localizedDescription ?? "WebSocket disconnected."); return
            }
            let data = bytes ?? Data()
            session.total += data.count
            session.frames += 1
            guard session.frames <= 4096, data.count <= Self.frameLimit, session.total <= 6 * Self.frameLimit else { fail(id,"WebSocket byte limit exceeded."); return }
            switch meta.opcode {
            case .text:
                guard let text = String(data:data,encoding:.utf8) else { fail(id,"Invalid WebSocket UTF-8."); return }
                post(id,type:"ReceiveString",value:text)
            case .binary: post(id,type:"ReceiveData",value:data.base64EncodedString())
            case .ping: post(id,type:"ReceivePing",value:data.base64EncodedString())
            case .pong: post(id,type:"ReceivePong",value:data.base64EncodedString())
            case .close:
                let code: UInt16
                switch meta.closeCode {
                case .protocolCode(let value): code = value.rawValue
                case .applicationCode(let value), .privateCode(let value): code = value
                @unknown default: code = 1006
                }
                close(id,code:Int(code),reason:String(data:data,encoding:.utf8) ?? "")
                return
            default: break
            }
            if let error { fail(id,error.localizedDescription) }
            else if sessions[id] === session { receive(id,session) }
        }
    }

    private func send(_ id: Int, type: String, value: String) throws {
        guard let session = sessions[id], session.open else { throw BobPluginFailure("The WebSocket is not open.") }
        let opcode: NWProtocolWebSocket.Opcode
        let bytes: Data
        if type == "text" { opcode = .text; bytes = Data(value.utf8) }
        else {
            guard let data = Data(base64Encoded:value) else { throw BobPluginFailure("Invalid WebSocket data.") }
            bytes = data
            switch type {
            case "binary": opcode = .binary
            case "ping": opcode = .ping
            case "pong": opcode = .pong
            default: throw BobPluginFailure("Unknown WebSocket message type.")
            }
        }
        let limit = opcode == .ping || opcode == .pong ? 125 : Self.frameLimit
        guard bytes.count <= limit, session.total + bytes.count <= 6 * Self.frameLimit else { throw BobPluginFailure("WebSocket byte limit exceeded.") }
        guard session.pendingSends < 32, session.frames < 4096 else { throw BobPluginFailure("WebSocket message limit exceeded.") }
        session.total += bytes.count
        session.frames += 1
        session.pendingSends += 1
        let metadata = NWProtocolWebSocket.Metadata(opcode:opcode)
        if opcode == .ping {
            metadata.setPongHandler(queue) { [weak self, weak session] error in
                guard let self, let session, sessions[id] === session else { return }
                if let error { fail(id,error.localizedDescription) }
                else { post(id,type:"ReceivePong",value:bytes.base64EncodedString()) }
            }
        }
        write(bytes,metadata:metadata,on:session) { [weak self, weak session] error in
            guard let self, let session, sessions[id] === session else { return }
            session.pendingSends -= 1
            if let error { fail(id,error.localizedDescription) }
        }
    }

    private func write(_ data: Data?, metadata: NWProtocolWebSocket.Metadata, on session: Session,
                       completion: @escaping @Sendable (NWError?) -> Void) {
        let context = NWConnection.ContentContext(identifier:"message",metadata:[metadata])
        session.connection.send(content:data,contentContext:context,isComplete:true,completion:.contentProcessed(completion))
    }

    private func post(_ id: Int, type: String, value:String = "") {
        guard events.count < 256, queuedBytes + value.utf8.count <= 2 * Self.frameLimit else {
            fail(id,"WebSocket event limit exceeded."); return
        }
        events.append(["id":id,"type":type,"value":value])
        queuedBytes += value.utf8.count
    }

    private func fail(_ id:Int, _ reason:String) {
        guard sessions[id] != nil else { return }
        if events.count >= 256 || queuedBytes >= 2 * Self.frameLimit {
            events.removeAll { $0["id"] as? Int == id }
            queuedBytes = events.reduce(0) { $0 + (($1["value"] as? String)?.utf8.count ?? 0) }
        }
        events.append(["id":id,"type":"Error","value":reason,"code":1])
        close(id,code:1006,reason:reason)
    }

    private func close(_ id:Int, code:Int, reason:String) {
        guard let session = sessions.removeValue(forKey:id) else { return }
        session.connection.cancel()
        events.append(["id":id,"type":"Close","code":code,"value":reason])
    }

    private func encode(_ object:[String:Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject:object) else { return "{}" }
        return String(decoding:data,as:UTF8.self)
    }
}
