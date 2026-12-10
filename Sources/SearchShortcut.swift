import AppKit
import Carbon
import SwiftUI

struct SearchShortcut: Codable, Equatable {
    let keyCode: UInt32?
    let modifiers: UInt32
    let keyName: String

    static let standard = Self(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | shiftKey), keyName: "空格")
    static let disabled = Self(keyCode: nil, modifiers: 0, keyName: "")

    var reservedAction: String? {
        guard keyCode == UInt32(kVK_Space) else { return nil }
        switch modifiers {
        case UInt32(cmdKey), UInt32(optionKey | cmdKey): return "聚焦搜索"
        case UInt32(controlKey): return "切换输入法"
        case UInt32(controlKey | optionKey): return "切换输入法或旁白"
        default: return nil
        }
    }

    var systemConflict: String? {
        guard let keyCode else { return nil }
        if let reservedAction { return reservedAction }
        var bindings: Unmanaged<CFArray>?
        let status = CopySymbolicHotKeys(&bindings)
        guard status == noErr, let entries = bindings?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let occupied = entries.contains {
            ($0["kHISymbolicHotKeyEnabled"] as? Bool) == true
                && ($0["kHISymbolicHotKeyCode"] as? UInt32) == keyCode
                && ($0["kHISymbolicHotKeyModifiers"] as? UInt32) == modifiers
        }
        return occupied ? "系统快捷键" : nil
    }

    init(keyCode: UInt32?, modifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    init(legacy: String?) {
        switch legacy {
        case "⌘⇧空格": self.init(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey), keyName: "空格")
        case "⌃⌥F": self.init(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey), keyName: "F")
        case "关闭": self = .disabled
        default: self = .standard
        }
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        let modifiers = [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
            .reduce(UInt32(0)) { $0 | (flags.contains($1.0) ? UInt32($1.1) : 0) }
        guard modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }
        let code = UInt32(event.keyCode)
        let namedKeys = [kVK_Space: "空格", kVK_Tab: "Tab", kVK_Return: "Return", kVK_Delete: "Delete",
                         kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        let name = namedKeys[Int(code)] ?? functionKeys.firstIndex(of: Int(code)).map { "F\($0 + 1)" }
            ?? event.charactersIgnoringModifiers?.trimmingCharacters(in: .controlCharacters).uppercased() ?? ""
        guard !name.isEmpty else { return nil }
        self.init(keyCode: code, modifiers: modifiers, keyName: name)
    }

    var title: String {
        guard keyCode != nil else { return "关闭" }
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.compactMap { modifiers & UInt32($0.0) == 0 ? nil : $0.1 }.joined() + keyName
    }
}

struct SearchShortcutSetting: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var model: DeskModel
    @State private var monitor: Any?
    @State private var instruction = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("打开搜索框的快捷键") {
                HStack(spacing: 8) {
                    Button(monitor == nil ? prefs.hotkey.title : "请按组合键…") {
                        if monitor == nil { record() }
                        else { stopRecording() }
                    }
                    .accessibilityLabel("录入打开搜索框的快捷键")
                    .accessibilityValue(monitor == nil ? prefs.hotkey.title : "正在录入")
                    .help("点击后按下新的组合键")
                    Menu {
                        Button("恢复默认") { choose(.standard) }
                        Button("关闭快捷键") { choose(.disabled) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("快捷键选项")
                }
            }
            let message = instruction.isEmpty ? model.shortcutError : instruction
            if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if monitor != nil { stopRecording() }
        }
    }

    private func record() {
        guard let window = NSApp.keyWindow else { return }
        model.setShortcutRecording(true)
        instruction = "请按组合键，按 Esc 取消。系统保留的组合（如 ⌘空格）无法录入。"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === window else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
            } else if let shortcut = SearchShortcut(event: event) {
                choose(shortcut)
            } else {
                instruction = "请使用 ⌘、⌃ 或 ⌥ 加一个按键。"
            }
            return nil
        }
        if monitor == nil { stopRecording() }
    }

    private func choose(_ shortcut: SearchShortcut) {
        stopRecording()
        model.configureShortcut(shortcut)
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            model.setShortcutRecording(false)
        } else if !instruction.isEmpty {
            model.setShortcutRecording(false)
        }
        instruction = ""
    }
}
