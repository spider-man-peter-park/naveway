import SwiftUI

extension View {
    func liveGroupedFormStyle() -> some View {
        LiveGroupedForm(content: formStyle(.grouped))
    }
}

private struct LiveGroupedForm<Content: View>: View {
    @Environment(\.locale) private var locale
    let content: Content

    var body: some View {
        if #available(macOS 26, *) {
            // Isolate the form from its parent layout. Otherwise each refresh can
            // leave AppKit tracking reveal interactions for all of the form's rows.
            FormHost(content: content.environment(\.locale, locale))
        } else {
            content
        }
    }
}

private struct FormHost<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let view = NSHostingView(rootView: content)
        // The surrounding stack sets the viewport. The form scrolls inside it.
        view.sizingOptions = []
        return view
    }

    func updateNSView(_ view: NSHostingView<Content>, context: Context) {
        view.rootView = content
    }
}
