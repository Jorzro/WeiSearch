import AppKit
import SwiftUI
import Combine
import Carbon
import CoreGraphics

private final class SearchPanel: NSPanel {
    var acceptsKeyboard = true
    override var canBecomeKey: Bool { acceptsKeyboard }
    var didHide: () -> Void = {}
    var stepDown: () -> Void = {}
    override func orderOut(_ sender: Any?) { super.orderOut(sender); didHide() }
    override func cancelOperation(_ sender: Any?) { stepDown() }
}

private final class ResultsWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var stepDown: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { stepDown() }
}

private final class PanelHost<Content:View>: NSHostingView<Content> {
    override func resetCursorRects() {
        super.resetCursorRects()
        for x in [0.0,bounds.width-4] {addCursorRect(NSRect(x:x,y:0,width:4,height:bounds.height),cursor:.resizeLeftRight)}
        for y in [0.0,bounds.height-4] {addCursorRect(NSRect(x:4,y:y,width:bounds.width-8,height:4),cursor:.resizeUpDown)}
    }
}

@MainActor enum OrbArtwork {
    static let image = Bundle.main.url(forResource:"AppIcon",withExtension:"icns")
        .flatMap(NSImage.init(contentsOf:))
}

private final class OrbFaceHost: NSHostingView<ThemedOrb> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class Orb: NSView {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { click(); return true }
    private var face: OrbFaceHost?
    var click = {}
    var settle = {}
    var start = NSPoint.zero, origin = NSPoint.zero
    var dragged = false
    var resizeSide: NSRectEdge?
    var initialFrame = NSRect.zero
    private var gripWidth: CGFloat { max(6,ceil(bounds.width * 0.10)) }
    private func side(at point:NSPoint)->NSRectEdge? {
        if point.x < gripWidth { return .minX }
        if point.x > bounds.maxX-gripWidth { return .maxX }
        if point.y < gripWidth { return .minY }
        if point.y > bounds.maxY-gripWidth { return .maxY }
        return nil
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        for x in [bounds.minX,bounds.maxX-gripWidth] {
            addCursorRect(NSRect(x:x,y:0,width:gripWidth,height:bounds.height),cursor:.resizeLeftRight)
        }
        for y in [bounds.minY,bounds.maxY-gripWidth] {
            addCursorRect(NSRect(x:gripWidth,y:y,width:bounds.width-2*gripWidth,height:gripWidth),cursor:.resizeUpDown)
        }
    }
    func apply(palette: SearchPalette, opacity: Double) {
        let view = ThemedOrb(palette: palette, opacity: opacity)
        if let face {
            face.rootView = view
        } else {
            let face = OrbFaceHost(rootView: view)
            face.sizingOptions = []
            face.frame = bounds
            face.autoresizingMask = [.width, .height]
            addSubview(face)
            self.face = face
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        resizeSide = side(at: convert(event.locationInWindow, from: nil))
        initialFrame = window.frame
        start = NSEvent.mouseLocation
        origin = initialFrame.origin
        dragged = false
    }
    override func mouseDragged(with event:NSEvent) {
        let p=NSEvent.mouseLocation
        if hypot(p.x-start.x,p.y-start.y)>3 { dragged=true }
        if dragged, let side=resizeSide {
            let dx=p.x-start.x,dy=p.y-start.y
            let delta:CGFloat
            switch side {case .minX:delta = -dx;case .maxX:delta = dx;case .minY:delta = -dy;default:delta = dy}
            let size = CGFloat(OrbSize.clamped(Double(initialFrame.width + delta)))
            let x=side == .minX ? initialFrame.maxX-size:initialFrame.minX
            let y=side == .minY ? initialFrame.maxY-size:initialFrame.minY
            window?.setFrame(NSRect(x:x,y:y,width:size,height:size),display:true)
        } else if dragged { window?.setFrameOrigin(NSPoint(x:origin.x+p.x-start.x,y:origin.y+p.y-start.y)) }
    }
    override func mouseUp(with event:NSEvent) { if dragged { settle() } else { click() } }
}

@main @MainActor final class Desktop:NSObject,NSApplicationDelegate {
    private static let reopenSearch = Notification.Name("cn.waneyzai.LingSearchDesk.reopenSearch")
    static func main() {
        let app = NSApplication.shared
        let current = NSRunningApplication.current
        if let id = current.bundleIdentifier {
            let owner = NSRunningApplication.runningApplications(withBundleIdentifier:id)
                .filter { !$0.isTerminated }
                .min { first,second in
                    let a = first.launchDate ?? .distantPast, b = second.launchDate ?? .distantPast
                    return a == b ? first.processIdentifier < second.processIdentifier : a < b
                }
            if let owner, owner.processIdentifier != current.processIdentifier {
                DistributedNotificationCenter.default().postNotificationName(reopenSearch,object:String(owner.processIdentifier),userInfo:nil,deliverImmediately:true)
                return
            }
        }
        let delegate = Desktop()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
    let prefs=Preferences(), input=WidgetInput()
    lazy var model=DeskModel(prefs:prefs,input:input)
    private lazy var preflight = Preflight(prefs:prefs)
    private var ready = false
    private var pendingSearch = false
    private var ball:SearchPanel!, composer:SearchPanel!, results:ResultsWindow!, settings:NSWindow!
    private enum Surface { case orb, bar, detail }
    private var surface: Surface = .orb
    private var resumesResults = false
    private var resultScreen: NSScreen?
    private var item:NSStatusItem!, bag=Set<AnyCancellable>(), shortcut:EventHotKeyRef?
    private var localKeys: Any?
    private var outsideClick: Any?
    private var windowVisibilityCheck: AnyCancellable?
    private func panel(_ width:CGFloat,_ height:CGFloat,_ resizable:Bool=true, nonactivating:Bool=false)->SearchPanel {
        var style: NSWindow.StyleMask = [.borderless]
        if resizable { style.insert(.resizable) }
        if nonactivating { style.insert(.nonactivatingPanel) }
        let w=SearchPanel(contentRect:NSRect(x:0,y:0,width:width,height:height),styleMask:style,backing:.buffered,defer:false)
        configureSearchWindow(w)
        w.isFloatingPanel = false
        w.hidesOnDeactivate = false
        return w
    }
    private func configureSearchWindow(_ window:NSWindow) {
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace,.managed]
        window.acceptsMouseMovedEvents = true
        window.animationBehavior = .none
        window.isMovableByWindowBackground = true
        window.hasShadow = true
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        NSApp.setActivationPolicy(.regular)
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(openSearchSurface),name:Self.reopenSearch,object:String(ProcessInfo.processInfo.processIdentifier))
        let size = CGFloat(prefs.orbSize)
        ball = panel(size,size,false,nonactivating:true)
        ball.acceptsKeyboard = false
        ball.isMovableByWindowBackground = false
        ball.isFloatingPanel = true
        ball.level = .statusBar
        ball.canHide = false
        ball.hidesOnDeactivate = false
        ball.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.canJoinAllApplications]
        composer=panel(460,44,nonactivating:true)
        results = ResultsWindow(contentRect:NSRect(x:0,y:0,width:830,height:600),
                                styleMask:[.borderless,.resizable],backing:.buffered,defer:false)
        configureSearchWindow(results)
        results.title = "搜索结果"
        results.collectionBehavior.formUnion([.primary,.fullScreenNone])
        // The input palette belongs to the current desktop even when an unrelated app stays active.
        composer.isFloatingPanel = true
        composer.level = .floating
        composer.collectionBehavior = ball.collectionBehavior
        composer.minSize=NSSize(width:340,height:44); composer.maxSize=NSSize(width:10000,height:44); results.minSize=NSSize(width:590,height:390)
        composer.didHide = {
            if self.input.isListening { self.input.toggleVoice() }
        }
        let orb=Orb()
        orb.setAccessibilityElement(true)
        orb.setAccessibilityRole(.button)
        orb.setAccessibilityLabel("WeiSearch 悬浮球")
        orb.toolTip = "展开搜索（右键打开菜单）"
        orb.setAccessibilityHelp("点击展开搜索，右键打开 WeiSearch 菜单")
        orb.click = { self.openSearchSurface() }
        orb.settle = {
            self.snap()
            let size = Double(self.ball.frame.width)
            if size != self.prefs.orbSize { self.prefs.orbSize = size }
        }
        orb.menu = menu()
        ball.contentView = orb
        let screen=NSScreen.main?.visibleFrame ?? .zero
        let stored=UserDefaults.standard.string(forKey:"orb.origin")
        ball.setFrameOrigin(stored.map(NSPointFromString) ?? NSPoint(x:screen.maxX-58,y:screen.midY))
        let host = PanelHost(rootView:ComposerView(model:model,input:input,prefs:prefs,fitContent:{ [weak self] height in
            DispatchQueue.main.async { self?.fitSearchBar(height) }
        }))
        host.sizingOptions = []
        composer.contentView = host
        results.contentView=PanelHost(rootView:ResultsView(model:model,input:input,prefs:prefs))
        settings=NSWindow(contentRect:NSRect(x:0,y:0,width:740,height:530),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        settings.level = .normal
        settings.collectionBehavior = [.primary,.fullScreenPrimary,.fullScreenAllowsTiling]
        let sidebar = NSButton(image:NSImage(systemSymbolName:"sidebar.left",accessibilityDescription:"切换设置侧栏")!,target:self,action:#selector(toggleSettingsSidebar))
        sidebar.isBordered = false
        sidebar.toolTip = "显示或隐藏设置侧栏"
        sidebar.setAccessibilityLabel("切换设置侧栏")
        sidebar.frame = NSRect(x:0,y:0,width:36,height:26)
        let titleControl = NSTitlebarAccessoryViewController()
        titleControl.layoutAttribute = .left
        titleControl.view = sidebar
        settings.addTitlebarAccessoryViewController(titleControl)
         settings.title="系统设置"; settings.isReleasedWhenClosed=false; settings.contentView=NSHostingView(rootView:SettingsView(prefs:prefs,model:model)); settings.center()
        model.dismissForAgent={self.showOrb()}
        composer.stepDown={self.showOrb()}
        results.stepDown={self.search()}
        model.showComposer={self.search()}; model.showResults={self.showResults()}
        model.showWebSettings={ [weak self] in
            guard let self else { return }
            self.model.settingsSection = .webSearch
            self.preferences()
        }
        model.repairLark = { [weak self] in await self?.preflight.reconnectLark() ?? false }
        model.repairAgent = { [weak self] in await self?.preflight.reconnectAgent() ?? false }
        let bar=NSMenu(); bar.addItem(withTitle:"",action:nil,keyEquivalent:"").submenu=menu()
        let edit=NSMenu(title:"编辑")
        for (title,key,action) in [("剪切","x","cut:"),("复制","c","copy:"),("全选","a","selectAll:")] { edit.addItem(withTitle:title,action:Selector(action),keyEquivalent:key) }
        let paste = NSMenuItem(title: "粘贴", action: #selector(pasteInSearch(_:)), keyEquivalent: "v")
        paste.target = self
        edit.insertItem(paste, at: 2)
        bar.addItem(withTitle:"",action:nil,keyEquivalent:"").submenu=edit; NSApp.mainMenu=bar
        InstallEventHandler(GetApplicationEventTarget(),{_,event,ptr in
            var received = EventHotKeyID()
            guard let event, let ptr,
                  GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&received) == noErr,
                  received.signature == 0x57494E47, received.id == 1 else { return OSStatus(eventNotHandledErr) }
            let app=Unmanaged<Desktop>.fromOpaque(ptr).takeUnretainedValue()
            DispatchQueue.main.async {app.search()}; return noErr
        },1,[EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))],Unmanaged.passUnretained(self).toOpaque(),nil)
        model.configureShortcut = { [weak self] setting in self?.changeShortcut(to: setting) }
        model.setShortcutRecording = { [weak self] active in
            guard let self else { return }
            if active { self.unregisterShortcut() }
            else { self.changeShortcut(to: self.prefs.hotkey) }
        }
        changeShortcut(to: prefs.hotkey)
        prefs.$edge.sink {self.snap($0)}.store(in:&bag)
        prefs.$orbSize.removeDuplicates().dropFirst().sink { [weak self] size in
            guard let self, Double(self.ball.frame.width) != size else { return }
            self.snap(size: CGFloat(size))
        }.store(in:&bag)
        prefs.$appearance.removeDuplicates().sink { [weak self] appearance in
            guard let self else { return }
            for window in [self.ball!, self.composer!, self.results!, self.settings!] as [NSWindow] {
                window.appearance = appearance.windowAppearance
            }
        }.store(in: &bag)
        Publishers.CombineLatest3(prefs.$appearance, prefs.$theme, prefs.$opacity)
            .sink { [weak orb] appearance, theme, opacity in
                orb?.apply(palette: SearchPalette(appearance: appearance, theme: theme), opacity: opacity)
            }.store(in: &bag)
        localKeys = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers == .command, event.charactersIgnoringModifiers == "v", self.pasteSearchImage() {
                return nil
            }
            if (event.keyCode == 53 || (modifiers == .command && event.charactersIgnoringModifiers == "m")), let key = NSApp.keyWindow, key === self.results || key === self.composer {
                self.closeWindow(); return nil
            }
            return event
        }
        NotificationCenter.default.addObserver(self,selector:#selector(settingsBecameKey),name:NSWindow.didBecomeKeyNotification,object:settings)
        for window in [composer!, results!] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(searchWindowVisibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activeApplicationChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(searchWindowVisibilityChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(self,selector:#selector(screenChanged),name:NSApplication.didChangeScreenParametersNotification,object:nil)
        if prefs.initializationCompleted {
            finishLaunch()
        } else {
            Task { await initializeAndLaunch() }
        }
    }
    private func initializeAndLaunch() async {
        await preflight.completeInitialization()
        guard !Task.isCancelled else { return }
        prefs.initializationCompleted = true
        finishLaunch()
    }
    private func finishLaunch() {
        ready = true
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        item.button?.image=NSImage(systemSymbolName:"sparkle.magnifyingglass",accessibilityDescription:"WeiSearch")
        item.menu=menu()
        item.button?.toolTip = "打开 WeiSearch 菜单"
        showOrb()
        if CommandLine.arguments.contains("--settings") { preferences() }
        else if pendingSearch || CommandLine.arguments.contains("--search") { search() }
        else if CommandLine.arguments.contains("--show-results") { showResults() }
        pendingSearch = false
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        guard ready else { pendingSearch = true; return false }
        if surface == .orb, settings.isVisible {
            settings.makeKeyAndOrderFront(nil)
        } else if surface == .detail, results.isVisible {
            results.makeKeyAndOrderFront(nil)
        } else {
            openSearchSurface()
        }
        return false
    }
    private func unregisterShortcut() {
        if let shortcut { UnregisterEventHotKey(shortcut);self.shortcut=nil }
    }
    private func registerShortcut(_ setting: SearchShortcut) -> OSStatus {
        guard let code = setting.keyCode else { return noErr }
        return RegisterEventHotKey(code, setting.modifiers, EventHotKeyID(signature: 0x57494E47,id: 1),
                                   GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &shortcut)
    }
    private func changeShortcut(to setting: SearchShortcut) {
        let previous = prefs.hotkey
        if let conflict = setting.systemConflict {
            model.shortcutError = "\(setting.title) 与 macOS 的\(conflict)冲突，请换一个组合键。"
            return
        }
        unregisterShortcut()
        let status = registerShortcut(setting)
        if status == noErr {
            if previous != setting { prefs.hotkey = setting }
            model.shortcutError = ""
        } else {
            if previous != setting, previous.systemConflict == nil { _ = registerShortcut(previous) }
            model.shortcutError = "\(setting.title) 无法注册，可能已被其他应用占用。请选择其他组合键。"
        }
    }
    private func menu()->NSMenu {
        let m=NSMenu(title:"WeiSearch")
        for (name,key,action) in [("系统设置…",",",#selector(preferences)),("打开最近的 Agent 会话","",#selector(lastSession)),("关闭悬浮窗","w",#selector(closeWindow)),("退出","q",#selector(quit))] {
            m.addItem(withTitle:name,action:action,keyEquivalent:key).target=self
        }
        return m
    }
    @objc private func lastSession() {
        guard ready else { return }
        guard let key = model.handoff.latestSessionKey() else {
            let alert = NSAlert(); alert.messageText = "暂无已创建的会话"; alert.runModal(); return
        }
        Task {
            do { try await model.handoff.reopen(key:key); model.dismissForAgent() }
            catch { let alert=NSAlert(error:error); alert.runModal() }
        }
    }
    func applicationWillTerminate(_ notification:Notification) {
        stopWatchingSearchWindows()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model.handoff.terminateRunningProcess()
        preflight.cancel()
        if let localKeys { NSEvent.removeMonitor(localKeys) }
        input.reset()
    }
    func applicationDidResignActive(_ notification:Notification) {
        parkSearchSurface()
    }
    @objc private func quit(){NSApp.terminate(nil)}
    @objc private func closeWindow(){
        if NSApp.keyWindow === results { search() }
        else if NSApp.keyWindow === composer { showOrb() }
        else { NSApp.keyWindow?.orderOut(nil) }
    }
    private func watchSearchWindows() {
        guard windowVisibilityCheck == nil else { return }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] _ in
            self?.parkSearchSurface()
        }
        windowVisibilityCheck = Timer.publish(every: 0.35, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.updateOrbVisibility(parkIfCovered: true) }
    }
    private func stopWatchingSearchWindows() {
        if let outsideClick { NSEvent.removeMonitor(outsideClick); self.outsideClick = nil }
        windowVisibilityCheck?.cancel()
        windowVisibilityCheck = nil
    }
    @objc private func activeApplicationChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        parkSearchSurface()
    }
    @objc private func settingsBecameKey() {
        if surface == .bar { parkSearchSurface() }
    }
    private func parkSearchSurface() {
        guard ready, surface != .orb, !input.isListening, !model.webProviderMenuOpen,
              NSApp.modalWindow == nil, composer.attachedSheet == nil, results.attachedSheet == nil else { return }
        showOrb(resumingResults: surface == .detail)
    }
    @objc private func searchWindowVisibilityChanged() {
        updateOrbVisibility()
    }
    private var activeSearchWindow: NSWindow? {
        switch surface {
        case .orb: return nil
        case .bar: return composer
        case .detail: return results
        }
    }
    private enum WindowVisibility { case visible, covered, unavailable }
    private func visibility(of window: NSWindow) -> WindowVisibility {
        guard window.isVisible, window.alphaValue > 0 else { return .unavailable }
        // A covering window does not always trigger an AppKit notification.
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return window.occlusionState.contains(.visible) ? .visible : .unavailable
        }
        guard let index = windows.firstIndex(where: { $0[kCGWindowNumber as String] as? Int == window.windowNumber }),
              let bounds = windows[index][kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return .unavailable }
        let covered = windows[..<index].contains { above in
            guard let owner = above[kCGWindowOwnerPID as String] as? Int32,
                  owner != ProcessInfo.processInfo.processIdentifier,
                  let layer = above[kCGWindowLayer as String] as? Int32,
                  layer >= CGWindowLevelForKey(.normalWindow), layer <= CGWindowLevelForKey(.floatingWindow),
                  above[kCGWindowAlpha as String] as? Double == 1,
                  let bounds = above[kCGWindowBounds as String] as? [String: Any],
                  let cover = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return cover.contains(frame)
        }
        return covered ? .covered : .visible
    }
    private func updateOrbVisibility(parkIfCovered: Bool = false) {
        guard ready else { return }
        switch activeSearchWindow.map(visibility(of:)) {
        case .visible?:
            if ball.isVisible { ball.orderOut(nil) }
        case .covered?:
            if parkIfCovered { parkSearchSurface() }
            revealOrb()
        case .unavailable?, nil:
            revealOrb()
        }
    }
    private func revealOrb() {
        if !ball.isVisible {
            fit(ball, ball.screen)
            ball.orderFrontRegardless()
        }
    }
    private func showOrb(resumingResults: Bool = false) {
        resumesResults = resumingResults
        surface = .orb
        stopWatchingSearchWindows()
        updateOrbVisibility()
        if results.isVisible { results.orderOut(nil) }
        if composer.isVisible { composer.orderOut(nil) }
    }
    private func present(_ w:NSWindow){
        if w === composer {
            composer.orderFrontRegardless()
            composer.makeKey()
            watchSearchWindows()
        } else if w === results {
            w.orderFrontRegardless()
            w.makeKeyAndOrderFront(nil)
            w.makeMain()
            watchSearchWindows()
        } else {
            if !NSApp.isActive { NSApp.activate() }
            w.makeKeyAndOrderFront(nil)
        }
    }
    private func pasteSearchImage() -> Bool {
        let key = NSApp.keyWindow
        guard NSApp.modalWindow == nil, key?.attachedSheet == nil else { return false }
        let searchFocused = (key === composer && input.composerSearchFocused)
            || (key === results && model.stage == .results && input.resultsSearchFocused)
        return searchFocused && input.pasteImage()
    }
    @objc private func pasteInSearch(_ sender: NSMenuItem) {
        if !pasteSearchImage() { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender) }
    }
    @objc private func toggleSettingsSidebar() { model.settingsSidebarVisible.toggle() }
    @objc private func preferences() {
        guard ready else { return }
        // Release the nonactivating search panel's borrowed keyboard focus first.
        if surface != .orb { showOrb(resumingResults: surface == .detail) }
        if settings.isMiniaturized { settings.deminiaturize(nil) }
        settings.orderFrontRegardless()
        present(settings)
        requestForegroundActivation()
    }
    @objc private func openSearchSurface() {
        if resumesResults || (surface == .detail && ball.isVisible) { showResults() }
        else { search() }
    }
    @objc private func search(){
        guard ready else { pendingSearch = true; return }
        let screen = (surface == .detail ? results.screen : nil) ?? ball.screen ?? NSScreen.main
        if !composer.isVisible {
            let b = ball.frame
            composer.setFrameOrigin(NSPoint(x:b.midX-composer.frame.width/2,y:b.midY-composer.frame.height/2))
            fit(composer,screen)
        }
        resumesResults = false
        surface = .bar
        present(composer)
        if results.isVisible { results.orderOut(nil) }
        updateOrbVisibility()
        DispatchQueue.main.async {NotificationCenter.default.post(name:Notification.Name("WeiSearchFocus"),object:nil)}
    }
    private func showResults(){
        guard ready else { return }
        let screen = composer.screen ?? ball.screen ?? NSScreen.main
        if let screen, resultScreen !== screen {
            let f=screen.visibleFrame
            let size=NSSize(width:max(590,f.width*0.66),height:max(390,f.height*0.75))
            results.setFrame(NSRect(x:f.midX-size.width/2,y:f.midY-size.height/2,width:size.width,height:size.height),display:true)
            resultScreen = screen
        }
        resumesResults = false
        surface = .detail
        fit(results,screen)
        present(results)
        if composer.isVisible { composer.orderOut(nil) }
        updateOrbVisibility()
        // The compact panel temporarily borrows the keyboard while another
        // app is active. Hand it back before requesting foreground activation.
        requestForegroundActivation()
    }
    private func requestForegroundActivation() {
        guard !NSApp.isActive else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at:Bundle.main.bundleURL,configuration:configuration)
    }
    @objc private func screenChanged(){
        snap()
        for w in [composer!,results!,settings!] {fit(w,w.screen)}
        updateOrbVisibility()
    }
    private func fitSearchBar(_ measured:CGFloat) {
        let height = max(44,ceil(measured))
        guard abs(composer.frame.height-height)>0.5 || composer.maxSize.height != height else {return}
        var frame = composer.frame
        frame.origin.y += frame.height-height
        frame.size.height = height
        // Relax the old height constraint before installing the newly measured one.
        composer.minSize = NSSize(width:340,height:min(height,composer.minSize.height))
        composer.maxSize = NSSize(width:10000,height:height)
        composer.minSize = NSSize(width:340,height:height)
        composer.setFrame(frame,display:true)
        fit(composer,composer.screen ?? ball.screen)
    }
    private func fit(_ w:NSWindow,_ screen:NSScreen?){
        guard !w.styleMask.contains(.fullScreen) else {return}
        guard let f=(screen ?? NSScreen.main)?.visibleFrame else{return}
        let frame = fittedFrame(w.frame, in: f)
        if frame != w.frame { w.setFrame(frame, display: true) }
    }

    private func fittedFrame(_ original: NSRect, in bounds: NSRect) -> NSRect {
        var frame = original
        frame.size.width = min(frame.width, bounds.width)
        frame.size.height = min(frame.height, bounds.height)
        frame.origin.x = max(bounds.minX, min(frame.minX, bounds.maxX - frame.width))
        frame.origin.y = max(bounds.minY, min(frame.minY, bounds.maxY - frame.height))
        return frame
    }

    private func snap(_ edge: String? = nil, size: CGFloat? = nil) {
        guard let screen = ball.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        var frame = fittedFrame(ball.frame, in: bounds)
        var placement = edge ?? prefs.edge
        if placement == "自由贴边" {
            let distances = [("左侧", frame.minX - bounds.minX), ("右侧", bounds.maxX - frame.maxX),
                             ("下边", frame.minY - bounds.minY), ("上边", bounds.maxY - frame.maxY)]
            if let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 < 22 {
                placement = nearest.0
            }
        }
        if let size {
            frame = fittedFrame(NSRect(x: frame.midX - size / 2, y: frame.midY - size / 2,
                                       width: size, height: size), in: bounds)
        }
        switch placement {
        case "左侧": frame.origin.x = bounds.minX
        case "右侧": frame.origin.x = bounds.maxX - frame.width
        case "上边": frame.origin.y = bounds.maxY - frame.height
        case "下边": frame.origin.y = bounds.minY
        default: break
        }
        if frame != ball.frame { ball.setFrame(frame, display: true) }
        UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: "orb.origin")
    }
}
