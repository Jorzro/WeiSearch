import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct GlassPanel<Content: View>: View {
    @ObservedObject var prefs: Preferences
    let content: Content

    init(prefs: Preferences, @ViewBuilder content: () -> Content) {
        self.prefs = prefs
        self.content = content()
    }

    var body: some View {
        let palette = prefs.palette
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ThemeSurface(outline: shape, palette: palette, opacity: prefs.opacity)
            }
            .clipShape(shape)
            .foregroundStyle(palette.ink)
            .searchAppearance(palette)
    }
}

struct ToolButton: View {
    let title: String
    let symbol: String
    var tint: NSColor? = nil
    let action: () -> Void
    @Environment(\.searchPalette) private var palette
    @State private var hovered = false

    var body: some View {
        Control(title: title, symbol: symbol, tint: tint ?? NSColor(palette.ink), action: action)
            .frame(width:27,height:28)
            .background(hovered ? palette.hover : palette.control, in: RoundedRectangle(cornerRadius: 7))
            .onHover { hovered = $0 }
            .buttonHint(title)
    }

    private struct Control: NSViewRepresentable {
        let title: String
        let symbol: String
        let tint: NSColor
        let action: () -> Void

        final class Coordinator: NSObject {
            var action: () -> Void = {}
            @objc func performAction() { action() }
        }
        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeNSView(context:Context) -> NSButton {
            let button = NSButton(title:"",target:context.coordinator,action:#selector(Coordinator.performAction))
            button.isBordered = false
            button.imagePosition = .imageOnly
            return button
        }
        func updateNSView(_ button:NSButton,context:Context) {
            if button.accessibilityLabel() != title || button.image == nil {
                button.image = NSImage(systemSymbolName:symbol,accessibilityDescription:title)?
                    .withSymbolConfiguration(.init(pointSize:13,weight:.semibold))
                button.setAccessibilityHelp(title)
                button.setAccessibilityLabel(title)
            }
            button.contentTintColor = tint
            button.isEnabled = context.environment.isEnabled
            context.coordinator.action = action
        }
    }
}

private struct IconActionMenu: NSViewRepresentable {
    let title: String
    let symbol: String
    let items: [(String, () -> Void)]
    @Environment(\.searchPalette) private var palette

    final class Coordinator: NSObject {
        var actions: [() -> Void] = []
        @objc func choose(_ item:NSMenuItem) {
            guard actions.indices.contains(item.tag) else { return }
            actions[item.tag]()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context:Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame:.zero,pullsDown:true)
        button.isBordered = false
        button.imagePosition = .imageOnly
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.addItem(withTitle:title)
        button.item(at:0)?.image = NSImage(systemSymbolName:symbol,accessibilityDescription:title)
        for (index,item) in items.enumerated() {
            button.addItem(withTitle:item.0)
            let entry = button.lastItem
            entry?.tag = index
            entry?.target = context.coordinator
            entry?.action = #selector(Coordinator.choose(_:))
        }
        button.setAccessibilityHelp(title)
        button.setAccessibilityLabel(title)
        return button
    }
    func updateNSView(_ button:NSPopUpButton,context:Context) {
        context.coordinator.actions = items.map { $0.1 }
        button.contentTintColor = NSColor(palette.ink)
    }
}

struct MainAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.searchPalette) private var palette
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.semibold)).foregroundStyle(palette.actionInk)
            .padding(.horizontal,16).padding(.vertical,8)
            .background(LinearGradient(colors: [palette.actionTop, palette.accent], startPoint: .topLeading, endPoint: .bottomTrailing),in:RoundedRectangle(cornerRadius:10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.48)
    }
}
struct ComposerView: View {
    @ObservedObject var model: DeskModel
    @ObservedObject var input: WidgetInput
    @ObservedObject var prefs: Preferences
    let fitContent: (CGFloat) -> Void
    @FocusState private var focus: Bool
    @State private var drop = false
    @State private var addPage = false
    var body:some View {
        GlassPanel(prefs:prefs) {
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:5) {
                    Image(systemName:"magnifyingglass").foregroundStyle(prefs.color).padding(.trailing,2)
                    TextField(prefs.cloud ? "搜索飞书与本地资料" : "搜索这台 Mac 上的文件",text:$input.query).textFieldStyle(.plain)
                        .font(.system(size:15,weight:.medium)).focused($focus).onSubmit { model.search() }
                        .accessibilityLabel("搜索问题").frame(minWidth:64,maxWidth:.infinity)
                    WebSearchButton(model: model, prefs: prefs)
                    IconActionMenu(title:"添加资料",symbol:"plus.circle",items:[
                        ("选择图片…", {input.chooseImages()}),
                        ("添加网页摘录…", {addPage=true})
                    ]).frame(width:26,height:28).buttonHint("添加资料")
                    ToolButton(title:input.isListening ? "结束语音输入" : "语音输入",symbol:input.isListening ? "stop.circle.fill":"mic",tint: input.isListening ? .systemRed : nil){input.toggleVoice()}
                    Divider().frame(height:17).padding(.horizontal,1)
                    ToolButton(title:"展开半屏",symbol:"arrow.up.left.and.arrow.down.right"){model.showResults()}
                }
                if !input.images.isEmpty || !input.pageContext.isEmpty || !input.notice.isEmpty {
                    SearchAttachments(input: input, editingPage: $addPage)
                }
            }.padding(.horizontal,13).padding(.vertical,8)
                .fixedSize(horizontal:false,vertical:true)
                .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { fitContent($0) }
        }.overlay { if drop { RoundedRectangle(cornerRadius:21).strokeBorder(prefs.color,lineWidth:2) } }
        .onDrop(of:[UTType.fileURL.identifier],isTargeted:$drop){ providers in
            for provider in providers { _=provider.loadObject(ofClass:URL.self) { url,_ in if let url{Task{@MainActor in input.addImages([url])}} } }
            return !providers.isEmpty
        }
        .popover(isPresented: $addPage) {
            WebExcerptEditor(input: input) { addPage = false }.searchAppearance(prefs.palette)
        }
        .onReceive(input.searchFocus) { target in
            if !addPage { focus = target == .composer }
        }
        .onChange(of: focus && !addPage, initial: true) { _, active in input.composerSearchFocused = active }
        .onDisappear { input.composerSearchFocused = false }
    }
}

private struct SearchAttachments: View {
    @Environment(\.searchPalette) private var palette
    @ObservedObject var input: WidgetInput
    @Binding var editingPage: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !input.images.isEmpty || !input.pageContext.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(input.images, id: \.self) { image in
                            HStack(spacing: 5) {
                                Label(input.imageTitle(image), systemImage: "photo").lineLimit(1)
                                removeButton("移除图片") { input.removeImage(image) }
                            }
                            .padding(5)
                            .background(palette.control, in: RoundedRectangle(cornerRadius: 6))
                        }
                        if !input.pageContext.isEmpty {
                            let excerpt = WebExcerpt(input.pageContext)
                            HStack(spacing: 5) {
                                Button { editingPage = true } label: {
                                    Label(excerpt.lines.first ?? excerpt.link?.host ?? "网页摘录", systemImage: "doc.plaintext")
                                        .lineLimit(1).frame(maxWidth: 145)
                                }
                                .buttonStyle(.plain).help("编辑网页摘录").accessibilityLabel("编辑网页摘录")
                                removeButton("移除网页摘录") { input.pageContext = ""; input.notice = "" }
                            }
                            .padding(5)
                            .background(palette.control, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }.font(.caption)
                }.scrollIndicators(.hidden)
            }
            if !input.notice.isEmpty {
                Text(input.notice).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func removeButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain).accessibilityLabel(title).buttonHint(title)
    }
}

private struct WebExcerptEditor: View {
    let input: WidgetInput
    let close: () -> Void
    @State private var text: String

    init(input: WidgetInput, close: @escaping () -> Void) {
        self.input = input
        self.close = close
        _text = State(initialValue: input.pageContext)
    }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("网页摘录").font(.headline)
            Text("粘贴网页中的相关段落，可另起一行附上原链接。")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.body).frame(width: 320, height: 100)
                .accessibilityLabel("网页摘录")
            HStack {
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("保存") {
                    input.pageContext = trimmed
                    input.notice = ""
                    close()
                }.disabled(trimmed.isEmpty)
            }
        }.padding(14)
    }
}

private struct PDFLocation: NSViewRepresentable {
    let url:URL, label:String
    func makeNSView(context:Context)->PDFView {let v=PDFView();v.autoScales=true;return v}
    func updateNSView(_ v:PDFView,context:Context) {
        if v.document?.documentURL != url {v.document=PDFDocument(url:url)}
        if let range=label.range(of:#"\d+"#,options:.regularExpression), let n=Int(label[range]),n>0,let p=v.document?.page(at:n-1){v.go(to:p)}
    }
}
private struct FileCopyMenu: View {
    @Environment(\.searchPalette) private var palette
    let copyFile: () -> Void
    let copyPath: () -> Void
    @State private var hovered = false

    var body: some View {
        IconActionMenu(title:"复制",symbol:"doc.on.doc",items:[
            ("复制文件",copyFile),
            ("复制文件路径",copyPath)
        ])
        .frame(width:28,height:28)
        .background(hovered ? palette.hover : palette.control, in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovered = $0 }
        .buttonHint("复制")
    }
}

struct TaskReferenceButton: View {
    let hit: SearchHit
    let included: Bool
    let action: () -> Void
    let enabled: Bool
    @Environment(\.searchPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Label(included ? (hovered && enabled ? "取消带入" : "已带入") : "带入任务",
                  systemImage: included ? (hovered && enabled ? "minus" : "checkmark") : "plus")
                .frame(minWidth: 76, maxWidth: 76, minHeight: 23)
                .contentTransition(.opacity)
                .padding(.horizontal, 4)
                .background(included ? palette.selected : hovered ? palette.hover : palette.control, in: Capsule())
                .overlay { Capsule().strokeBorder(included ? palette.accent.opacity(0.30) : palette.border) }
                .foregroundStyle(included ? palette.accent : palette.ink)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: included)
        .accessibilityLabel((included ? "从任务移除 " : "带入任务 ") + hit.title)
        .accessibilityValue(included ? "已带入" : "未带入")
        .help(included ? "再次点击可取消带入" : "在创建任务时自动勾选")
    }
}

struct ResultsView: View {
    private enum Source { case cloud, local, web }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: DeskModel
    @ObservedObject var input: WidgetInput
    @ObservedObject var prefs: Preferences
    @State private var fileActionFeedback: String?
    @State private var collapsedSources: Set<Source> = []
    @State private var hoveredSource: Source?
    @FocusState private var searchFocused: Bool
    @State private var editingPage = false
    @State private var connectingCloud = false
    @StateObject private var cloudFlow = LarkFlow()
    @State private var requestID = UUID()
    private var palette: SearchPalette { prefs.palette }
    private var secondary: Color { palette.secondary }
    var body:some View {
        GlassPanel(prefs:prefs) {
            VStack(alignment:.leading,spacing:0){
                HStack {
                    if model.stage == .results {
                        Label("搜索结果",systemImage:"paperplane.circle.fill").foregroundStyle(prefs.color)
                    } else {
                        Button {model.back()} label:{Label(model.backTitle,systemImage:"chevron.left").padding(.horizontal,5).frame(minHeight:28).contentShape(Rectangle())}.buttonStyle(.plain).help("返回"+model.backTitle)
                    }
                    Spacer()
                    if model.stage == .source, let hit = model.source, !hit.isCloud {
                        taskReferenceButton(hit)
                    }
                    if model.stage == .results && !model.context.images.isEmpty {
                        Label("已附 \(model.context.images.count) 张图片",systemImage:"photo").font(.caption).foregroundStyle(secondary)
                    }
                    Button {model.showComposer()} label:{Label("最小化",systemImage:"rectangle.compress.vertical").padding(.horizontal,5).frame(minHeight:28).contentShape(Rectangle())}
                        .buttonStyle(.plain).buttonHint("最小化为搜索框（⌘M）").accessibilityLabel("最小化为搜索框")
                }.font(.callout).padding(.horizontal,25).padding(.top,20)
                switch model.stage {
                case .results: searchContent
                case .prepare: prepareContent
                case .source: sourceContent
                }
            }
        }
    }
    private var searchContent:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:9) {
                Image(systemName:"magnifyingglass").foregroundStyle(prefs.color)
                TextField(prefs.cloud ? "搜索飞书与本地资料" : "搜索这台 Mac 上的文件",text:$input.query).textFieldStyle(.plain)
                    .font(.system(size:16)).accessibilityLabel("半屏搜索问题")
                    .focused($searchFocused).onSubmit { model.search() }
                WebSearchButton(model: model, prefs: prefs)
            }.padding(9)
                .background(palette.field, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(palette.border, lineWidth: 0.8).allowsHitTesting(false) }
                .padding(.horizontal,25).padding(.top,12)
            SearchAttachments(input: input, editingPage: $editingPage).padding(.horizontal,25)
            if model.searching || (!model.context.question.isEmpty && model.context.question != input.query.trimmingCharacters(in:.whitespacesAndNewlines)) {
                HStack(alignment:.firstTextBaseline,spacing:12) {
                    if !model.context.question.isEmpty && model.context.question != input.query.trimmingCharacters(in:.whitespacesAndNewlines) { Text("当前结果来自“" + model.context.question + "”").font(.callout).lineLimit(1) }
                    Spacer()
                    if model.searching { Button("停止搜索") { model.stopSearch() } }
                }.padding(.horizontal,25).padding(.top,13)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    let batch = model.searchBatch
                    if batch.cloudState != .hidden {
                        resultGroup(.cloud,title:"飞书云文档",symbol:"doc.text",tint:prefs.color,state:batch.cloudState,
                                    hits:batch.hits.filter(\.isCloud),notices:batch.cloudNotices,issue:batch.cloudIssue)
                    }
                    if batch.localState != .hidden {
                        if batch.cloudState != .hidden { Divider().padding(.vertical,8).accessibilityHidden(true) }
                        resultGroup(.local,title:"本地文件",symbol:"folder",tint: prefs.color,state:batch.localState,
                                    hits:batch.hits.filter { !$0.isCloud },notices:batch.notices)
                    }
                    let web = model.webResults
                    if web.state != .hidden {
                        if batch.cloudState != .hidden || batch.localState != .hidden {
                            Divider().padding(.vertical,8).accessibilityHidden(true)
                        }
                        let title = web.provider.map { "网页 · " + $0.title } ?? "网页"
                        resultGroup(.web,title:title,symbol:"globe",tint:prefs.color,state:web.state,
                                    hits:web.hits,notices:web.notice.map { [$0] } ?? [])
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,25).padding(.vertical,14)
            }
            Divider()
            HStack {
                if model.searchBatch.cloudState == .hidden && !model.submittedCloudQuery.isEmpty {
                    Button("也在飞书搜“" + model.submittedCloudQuery + "”") {
                        requestID = model.cloudRequestId
                        connectingCloud = true
                    }.buttonStyle(.link).lineLimit(1).truncationMode(.middle)
                        .help("连接飞书，仅补搜已提交的关键词")
                } else {
                    Button("修改搜索"){model.showComposer()}.buttonStyle(.plain).help("修改搜索条件")
                }
                Spacer()
                if let fileActionFeedback {
                    Text(fileActionFeedback).font(.callout).foregroundStyle(secondary)
                }
                if model.canPrepareTask {
                    if !model.taskMaterialSelection.isEmpty {
                        Text("已带入 \(model.taskMaterialSelection.count) 项")
                            .font(.caption).monospacedDigit().foregroundStyle(secondary)
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.taskMaterialSelection.count)
                    }
                    Button("去创建任务") { model.prepare() }
                        .buttonStyle(MainAction()).help("用搜索结果准备任务")
                }
            }.padding(.horizontal,25).padding(.vertical,11)
        }
        .sheet(isPresented:$connectingCloud,onDismiss:{ cloudFlow.cancel(model.larkSetup) }) {
            VStack(alignment:.leading,spacing:15) {
                Text("在飞书搜索“" + model.submittedCloudQuery + "”").font(.title3.bold()).lineLimit(2)
                LarkConnectionView(setup:model.larkSetup,prefs:prefs,flow:cloudFlow) {
                    connectingCloud = false
                    model.supplementCloud(requestID)
                }
                Divider()
                HStack {
                    Spacer()
                    Button("返回结果") {
                        cloudFlow.cancel(model.larkSetup)
                        connectingCloud = false
                    }.keyboardShortcut(.cancelAction)
                }
            }.padding(22).frame(width:480).searchAppearance(prefs.palette)
        }
        .popover(isPresented: $editingPage) {
            WebExcerptEditor(input: input) { editingPage = false }.searchAppearance(prefs.palette)
        }
        .onReceive(input.searchFocus) { target in
            if !editingPage && !connectingCloud { searchFocused = target == .results }
        }
        .onChange(of: searchFocused && !editingPage, initial: true) { _, active in input.resultsSearchFocused = active }
        .onDisappear {
            input.resultsSearchFocused = false
            if connectingCloud { cloudFlow.cancel(model.larkSetup); connectingCloud = false }
        }
        .task(id:fileActionFeedback) {
            guard fileActionFeedback != nil else { return }
            do {
                try await Task.sleep(for:.seconds(2))
                fileActionFeedback = nil
            } catch {
                // The results closed or a newer file action replaced this one.
            }
        }
    }
    private func resultGroup(_ source:Source,title:String,symbol:String,tint:Color,state:SearchSourceState,
                             hits:[SearchHit],notices:[String],issue:CloudAccessIssue? = nil) -> some View {
        let collapsed = collapsedSources.contains(source)
        return Group {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    if collapsed { collapsedSources.remove(source) }
                    else { collapsedSources.insert(source) }
                }
            } label: {
                HStack(spacing:8) {
                    Label(title,systemImage:symbol).font(.headline).foregroundStyle(tint)
                    Text("\(hits.count) 条").monospacedDigit().foregroundStyle(secondary)
                    Spacer()
                    if state == .searching {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text("搜索中…").foregroundStyle(secondary)
                    } else if state == .stopped {
                        Text("已停止").foregroundStyle(secondary)
                    }
                    Image(systemName:"chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(secondary)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width:16)
                }
                .font(.caption).padding(.horizontal,8).frame(minHeight:32)
                .background(hoveredSource == source ? palette.control : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering { hoveredSource = source }
                else if hoveredSource == source { hoveredSource = nil }
            }
            .accessibilityLabel(title)
            .accessibilityValue("\(hits.count) 条，\(collapsed ? "已折叠" : "已展开")")
            .accessibilityHint(collapsed ? "展开此来源" : "折叠此来源")

            if !collapsed {
                if let issue {
                    HStack(spacing:12) {
                        Text(issue.message)
                        Spacer()
                        Button(model.recoveringCloud ? "正在恢复…" : issue.action) { requestID = model.cloudRequestId; connectingCloud = true }
                            .disabled(model.recoveringCloud)
                    }.padding(12).background(palette.field, in: RoundedRectangle(cornerRadius: 10))
                }
                if state == .finished && hits.isEmpty && issue == nil && notices.isEmpty {
                    Text("暂无匹配结果").font(.callout).foregroundStyle(secondary).padding(.vertical,4)
                }
                ForEach(notices,id:\.self) {
                    Text($0).font(.caption).foregroundStyle(secondary).textSelection(.enabled)
                }
                ForEach(hits) { hit in resultCard(hit,tint:tint) }
                if source == .web {
                    if let recovery = model.webResults.recovery, model.canRetryWebSearch(recovery) {
                        WebSearchRecoveryView(recovery: recovery, model: model).id(recovery.id)
                    } else if model.webResults.needsSettings {
                        Button("打开搜索引擎设置") { model.showWebSettings() }
                    }
                }
            }
        }
    }

    @ViewBuilder private func resultCard(_ hit:SearchHit,tint:Color) -> some View {
        if hit.isWeb == true {
            WebSearchResultCard(hit: hit, tint: tint, preview: { model.view(hit) },
                                open: { openOriginal(hit) }, copy: { copyWebLink(hit.url) },
                                taskReference: taskReferenceButton(hit))
        } else {
            fileOrDocumentCard(hit, tint: tint)
        }
    }

    private func taskReferenceButton(_ hit: SearchHit) -> TaskReferenceButton {
        TaskReferenceButton(hit: hit, included: model.hasTaskPick(hit),
                            action: { model.toggleTaskPick(hit) }, enabled: model.canToggleTaskPick)
    }

    private func fileOrDocumentCard(_ hit: SearchHit, tint: Color) -> some View {
        let isLocalFile = !hit.isCloud && hit.url.isFileURL
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if isLocalFile && !TaskMaterial.isLocalImage(hit) {
                    NSWorkspace.shared.activateFileViewerSelecting([hit.url])
                } else {
                    model.view(hit)
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(hit.title).font(.headline)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right").font(.caption)
                            .foregroundStyle(secondary).accessibilityHidden(true)
                    }
                    Text(hit.resultLocation).font(.caption).foregroundStyle(secondary)
                        .lineLimit(1).truncationMode(.middle)
                    if !hit.snippet.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Capsule().fill(tint.opacity(0.65)).frame(width: 1)
                            Text(hit.snippet).font(.body).lineLimit(3).lineSpacing(2)
                        }.fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, isLocalFile ? 33 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isLocalFile && !TaskMaterial.isLocalImage(hit) ? "在访达中显示" : "查看命中详情")
            HStack {
                if isLocalFile {
                    Button { model.view(hit) } label: { Label("预览", systemImage: "doc.text") }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                Spacer()
                taskReferenceButton(hit)
            }
        }
        .padding(12)
        .background(model.hasTaskPick(hit) ? palette.selected : palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.border).allowsHitTesting(false) }
        .overlay(alignment: .topTrailing) {
            if isLocalFile {
                FileCopyMenu(copyFile: { copyLocalFile(hit.url, asPath: false) },
                             copyPath: { copyLocalFile(hit.url, asPath: true) })
                    .padding(.top, 7).padding(.trailing, 9)
            }
        }
    }

    private func copyLocalFile(_ url:URL,asPath:Bool) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        let copied = asPath ? clipboard.setString(url.path,forType:.string) : clipboard.writeObjects([url as NSURL])
        let message = copied ? (asPath ? "已复制文件路径" : "已复制文件") : "复制失败，请重试"
        fileActionFeedback = message
        AccessibilityNotification.Announcement(message).post()
    }

    private func copyWebLink(_ url: URL) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        let message = clipboard.setString(url.absoluteString, forType: .string) ? "已复制原链接" : "复制失败，请重试"
        fileActionFeedback = message
        AccessibilityNotification.Announcement(message).post()
    }

    private var prepareContent: some View {
        TaskReviewView(model: model)
    }

    @ViewBuilder private var sourceContent:some View {
        if let hit=model.source, hit.isWeb == true {
            VStack(alignment: .trailing, spacing: 6) {
                WebResultPreview(hit: hit, copyLink: copyWebLink).id(hit.id)
                if let fileActionFeedback { Text(fileActionFeedback).font(.caption).foregroundStyle(secondary) }
            }.padding(.horizontal,25).padding(.vertical,12)
        } else if let hit=model.source, hit.isCloud {
            CloudDocumentView(hit: hit, taskReference: taskReferenceButton(hit)).id(hit.id)
                .padding(.horizontal,12).padding(.top,8).padding(.bottom,12)
        } else if let hit=model.source {
            VStack(alignment:.leading,spacing:10){
                Text(hit.title).font(.title2.bold())
                Text(hit.location).font(.caption).foregroundStyle(secondary)
                if TaskMaterial.isLocalImage(hit), hit.localNeedsPermission != true, let image = NSImage(contentsOf: hit.url) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel(hit.title)
                } else if hit.url.isFileURL && hit.url.pathExtension.lowercased() == "pdf" && hit.localNeedsPermission != true {PDFLocation(url:hit.url,label:hit.location)}
                else {ScrollView {Text(hit.snippet.isEmpty ? "打开原件查看完整内容。":hit.snippet).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(13)}
                    .background(palette.card, in: RoundedRectangle(cornerRadius: 12))}
                Spacer(minLength:0);Text(hit.url.isFileURL ? hit.url.path : hit.url.absoluteString).font(.caption).foregroundStyle(secondary).textSelection(.enabled)
                HStack {
                    Button("打开原件"){openOriginal(hit)}.help("打开来源原件")
                    if hit.localNeedsPermission == true {
                        Button("授权读取目录…") { model.grantAccess(to:hit) }.help("授权补查该目录")
                    }
                    if hit.url.isFileURL {Button("在 Finder 中定位"){NSWorkspace.shared.activateFileViewerSelecting([hit.url])}.help("在 Finder 中定位文件")}
                }
            }.padding(25)
        }
    }
    private func openOriginal(_ hit:SearchHit){
        if hit.isCloud { model.view(hit); return }
        if !NSWorkspace.shared.open(hit.url) {let alert=NSAlert();alert.messageText="无法打开原件";alert.informativeText=hit.url.isFileURL ? hit.url.path : hit.url.absoluteString;alert.runModal()}
    }
}
