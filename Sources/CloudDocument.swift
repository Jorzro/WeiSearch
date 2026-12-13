import SwiftUI
import WebKit

@MainActor private final class DocumentBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    let web: WKWebView
    let original: URL
    @Published var host = ""
    @Published var loading = true
    @Published var problem: String?
    @Published var canGoBack = false
    private var popups = [NSWindow: WKWebView]()

    init(url: URL) {
        original = url
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        web = WKWebView(frame:.zero,configuration:configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.underPageBackgroundColor = .white
        web.setAccessibilityLabel("飞书原页")
        reloadOriginal()
    }

    func reloadOriginal() {
        problem = nil
        web.load(URLRequest(url:original))
    }

    private func update(_ view: WKWebView) {
        guard view === web else { return }
        host = view.url?.host ?? original.host ?? ""
        canGoBack = web.canGoBack
        loading = web.isLoading
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === web else { return }
        loading = true
        problem = nil
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { update(webView) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { update(webView) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(webView,error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(webView,error) }
    private func failed(_ view: WKWebView, _ error: Error) {
        let e = error as NSError
        guard view === web, e.code != NSURLErrorCancelled, e.domain != "WebKitErrorDomain" || e.code != 102 else { return }
        loading = false; problem = e.localizedDescription
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        if view === web { loading = false; problem = "网页进程已关闭，请重新加载。" }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        if ["http","https","about","blob","data"].contains(scheme) { decisionHandler(.allow); return }
        if ["lark","feishu","larksuite","mailto"].contains(scheme), action.navigationType == .linkActivated, let url=action.request.url {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        let child = WKWebView(frame:.zero,configuration:configuration)
        child.uiDelegate = self; child.navigationDelegate = self
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:590),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        window.title = "飞书网页"; window.isReleasedWhenClosed = false
        window.contentView = child; window.delegate = self; popups[window] = child
        web.window?.addChildWindow(window,ordered:.above)
        window.center(); window.makeKeyAndOrderFront(nil)
        return child
    }
    func webViewDidClose(_ view: WKWebView) { if view !== web { view.window?.close() } }
    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow { popups[window] = nil }
    }
    func closePopups() {
        for window in Array(popups.keys) { window.close() }
    }
}

private struct WebSurface: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context:Context) -> WKWebView { web }
    func updateNSView(_ view:WKWebView,context:Context) {}
}

struct CloudDocumentView: View {
    @Environment(\.searchPalette) private var palette
    let hit: SearchHit
    let taskReference: TaskReferenceButton
    @StateObject private var browser: DocumentBrowser

    init(hit: SearchHit, taskReference: TaskReferenceButton) {
        self.hit = hit
        self.taskReference = taskReference
        _browser = StateObject(wrappedValue: DocumentBrowser(url:hit.url))
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"doc.text").foregroundStyle(palette.accent)
                VStack(alignment:.leading,spacing:2) {
                    Text(hit.title).font(.headline).lineLimit(1)
                    Text(browser.host.isEmpty ? (hit.url.host ?? "") : browser.host)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                taskReference
                if browser.canGoBack {
                    ToolButton(title:"网页后退",symbol:"chevron.backward") { browser.web.goBack() }
                }
                ToolButton(title:"刷新文档",symbol:"arrow.clockwise") {
                    if browser.problem != nil {browser.reloadOriginal()} else {browser.web.reload()}
                }
                ToolButton(title:"在外部打开",symbol:"arrow.up.forward.app") { NSWorkspace.shared.open(hit.url) }
            }.buttonStyle(.plain).padding(.horizontal,12).padding(.vertical,7)
            Divider()
            ZStack {
                WebSurface(web:browser.web)
                if browser.loading {
                    VStack { ProgressView().progressViewStyle(.linear); Spacer() }.allowsHitTesting(false)
                }
                if let issue=browser.problem {
                    VStack(spacing:9) {
                        Text("飞书原页未能载入").font(.headline)
                        Text(issue).font(.caption)
                        Button("重新打开飞书原页"){browser.reloadOriginal()}.help("重新加载飞书文档")
                    }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:.windowBackgroundColor))
                }
            }
        }.background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius:12))
            .onDisappear {browser.closePopups()}
    }
}
