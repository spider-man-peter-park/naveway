import AppKit
import SwiftUI
import WebKit

struct RichTranslationDocument: View {
    @VerbatimTranslationText var text: String
    let markdownSource: BobMarkdownSource?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var remoteImages = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("Load remote HTTPS images", isOn: $remoteImages)
                    .help("Allow this document to contact image hosts.")
                Spacer()
                Button("Copy Source") { copyToClipboard(text) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding([.horizontal, .top])
            if let index = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "RichMarkdown") {
                MarkdownWebDocument(text: text, index: index, remoteImages: remoteImages, markdownSource: markdownSource)
                    .id(markdownSource)
                    .id(remoteImages)
            } else {
                ScrollView { Text(text).textSelection(.enabled).padding() }
            }
        }.frame(minWidth: 580, minHeight: 400)
    }
}

struct MarkdownWebDocument: NSViewRepresentable {
    @VerbatimTranslationText var text: String
    let index: URL
    let remoteImages: Bool
    let markdownSource: BobMarkdownSource?

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func configuration(markdownSource: BobMarkdownSource?, store: BobPluginStore = .shared) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        if let markdownSource {
            configuration.setURLSchemeHandler(BobMarkdownImageHandler(source: markdownSource, store: store), forURLScheme: "bob-plugin")
        }
        return configuration
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: Self.configuration(markdownSource: markdownSource))
        let coordinator = context.coordinator
        coordinator.index = index
        coordinator.text = text
        coordinator.remoteImages = remoteImages
        view.navigationDelegate = coordinator
        guard !remoteImages else {
            view.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
            return view
        }

        // The block applies to renderer-created elements as well as Markdown image tokens.
        let source = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "NavewayOfflineMarkdown-v1",
                                                                encodedContentRuleList: source) { [weak view] list, _ in
            guard let view else { return }
            if let list {
                view.configuration.userContentController.add(list)
                view.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
            } else { view.loadHTMLString("<p>Offline document rules could not be loaded.</p>", baseURL: nil) }
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        // Code copied from the document must use the exact spelling of the latest result.
        guard !coordinator.text.utf8.elementsEqual(text.utf8) else { return }
        coordinator.text = text
        coordinator.render(view)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var index: URL?
        var text = ""
        var remoteImages = false
        private var ready = false
        private var renderRevision = 0

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView.url?.standardizedFileURL == index?.standardizedFileURL else { return }
            ready = true
            render(webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["https","http"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            if let url = action.request.url, let index, url.isFileURL,
               url.standardizedFileURL.path == index.standardizedFileURL.path {
                decisionHandler(.allow)
            } else if action.request.url?.absoluteString == "about:blank" { decisionHandler(.allow) }
            else { decisionHandler(.cancel) }
        }

        func render(_ view: WKWebView) {
            guard ready else { return }
            let source = text
            renderRevision &+= 1
            let revision = renderRevision
            Task { @MainActor in
                guard revision == renderRevision else { return }
                do {
                    _ = try await view.callAsyncJavaScript("return await renderDocument(source, canLoadImages)",
                                                            arguments: ["source": source, "canLoadImages": remoteImages],
                                                            in: nil, contentWorld: .page)
                } catch {
                    guard revision == renderRevision else { return }
                    _ = try? await view.callAsyncJavaScript("document.getElementById('document').textContent = source",
                                                           arguments: ["source": source], in: nil, contentWorld: .page)
                }
            }
        }
    }
}

@MainActor
private final class BobMarkdownImageHandler: NSObject, WKURLSchemeHandler {
    private let source: BobMarkdownSource
    private let store: BobPluginStore
    private var assets: Task<BobMarkdownAssets?, Never>?
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(source: BobMarkdownSource, store: BobPluginStore) {
        self.source = source
        self.store = store
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.host == source.identifier else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let key = ObjectIdentifier(urlSchemeTask)
        let assets = loadAssets()
        loads[key] = Task { [weak self] in
            let image = await assets.value?.image(at: url)
            guard !Task.isCancelled else { return }
            self?.loads[key] = nil
            guard let image else {
                urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
                return
            }
            let response = URLResponse(url: url, mimeType: image.mediaType,
                                       expectedContentLength: image.data.count, textEncodingName: nil)
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(image.data)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        loads.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    private func loadAssets() -> Task<BobMarkdownAssets?, Never> {
        if let assets { return assets }
        let pending = Task { [store, source] in try? await store.markdownAssets(for: source) }
        assets = pending
        return pending
    }

    deinit {
        assets?.cancel()
        loads.values.forEach { $0.cancel() }
    }
}
