import AppKit
import SwiftUI
import WebKit

struct RichTranslationDocument: View {
    let text: String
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
                MarkdownWebDocument(text: text, index: index, remoteImages: remoteImages)
                    .id(remoteImages)
            } else {
                ScrollView { Text(text).textSelection(.enabled).padding() }
            }
        }.frame(minWidth: 580, minHeight: 400)
    }
}

private struct MarkdownWebDocument: NSViewRepresentable {
    let text: String
    let index: URL
    let remoteImages: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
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
        if coordinator.text != text {
            coordinator.text = text
            coordinator.render(view)
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var index: URL?
        var text = ""
        var remoteImages = false
        private var ready = false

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
            Task { @MainActor in
                do {
                    _ = try await view.callAsyncJavaScript("return await renderDocument(source, canLoadImages)",
                                                            arguments: ["source": source, "canLoadImages": remoteImages],
                                                            in: nil, contentWorld: .page)
                } catch {
                    guard text == source else { return }
                    _ = try? await view.callAsyncJavaScript("document.getElementById('document').textContent = source",
                                                           arguments: ["source": source], in: nil, contentWorld: .page)
                }
            }
        }
    }
}
