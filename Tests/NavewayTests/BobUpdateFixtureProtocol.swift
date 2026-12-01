import Foundation

/// Immutable per-path fixtures. Each test uses distinct routes and synthetic payloads.
final class BobUpdateFixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Page { let status:Int; let data:Data; var location:String? = nil }
    private static let lock = NSLock()
    private static var pages = [String:Page]()
    private static var requests = [URLRequest]()
    static func serve(_ url:URL,_ page:Page) { lock.withLock { pages[url.absoluteString]=page } }
    static func requested(_ url:URL) -> [URLRequest] { lock.withLock { requests.filter { $0.url == url } } }
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url=request.url else { return }
        let page=Self.lock.withLock {
            Self.requests.append(request)
            return Self.pages[url.absoluteString] ?? Page(status:404,data:Data())
        }
        var headers=["Content-Length":String(page.data.count)]
        headers["Location"]=page.location
        let response=HTTPURLResponse(url:url,statusCode:page.status,httpVersion:"HTTP/1.1",headerFields:headers)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:page.data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
