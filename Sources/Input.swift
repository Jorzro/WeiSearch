import AppKit
import Combine
import Vision
import Speech
import AVFoundation
import UniformTypeIdentifiers

@MainActor final class WidgetInput: ObservableObject {
    @Published var query = ""
    @Published var images: [URL] = []
    @Published var pageContext = ""
    @Published var notice = ""
    @Published var isListening = false
    enum SearchField { case composer, results }
    let searchFocus = PassthroughSubject<SearchField?, Never>()
    var composerSearchFocused = false
    var resultsSearchFocused = false
    @Published private var recognized: [URL: String] = [:]
    var retrievalContext: [String] {
        func excerpt(_ text: String, limit: Int) -> String {
            String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(limit))
        }
        let page = WebExcerpt(pageContext).lines
        var seen = Set<String>()
        let parts = page.prefix(2).map { excerpt($0, limit: 72) }
            + images.compactMap { recognized[$0] }.map { excerpt($0, limit: max(12, min(64, 192 / max(1, images.count)))) }
        return parts.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    func removeImage(_ url: URL) {
        images.removeAll { $0 == url }
        recognized.removeValue(forKey: url)
        if images.isEmpty { notice = "" }
    }
    deinit {
        for url in owned { try? FileManager.default.removeItem(at: url) }
    }
    private var generation = UUID()
    private var voice = UUID()
    private var owned = [URL]()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var tapped = false
    var isRecognizingImages: Bool { images.contains { recognized[$0] == nil } }
    func imageTitle(_ url: URL) -> String { owned.contains(url) ? "粘贴的图片" : url.lastPathComponent }

    func chooseImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { addImages(panel.urls) }
    }
    func addImages(_ urls: [URL]) {
        for url in urls where !images.contains(url) {
            guard url.isFileURL, NSImage(contentsOf: url) != nil else { notice = "无法读取图片"; continue }
            notice = ""
            images.append(url)
            let token = generation
            Task {
                let words = await Task.detached(priority: .utility) {
                    let r = VNRecognizeTextRequest()
                    r.automaticallyDetectsLanguage = true
                    try? VNImageRequestHandler(url: url).perform([r])
                    return r.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
                }.value
                guard generation == token, images.contains(url) else { return }
                recognized[url] = words
                if !isRecognizingImages {
                    notice = images.contains { recognized[$0]?.isEmpty == false }
                        ? "已识别图片文字，可按回车搜索" : "图片中未识别到文字，可输入搜索词"
                }
            }
        }
    }
    private func temporary(_ ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        owned.append(url)
        return url
    }
    func pasteImage(from clipboard: NSPasteboard = .general) -> Bool {
        if let files = clipboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]) as? [URL], !files.isEmpty {
            addImages(files)
            return true
        }
        guard let image = NSImage(pasteboard: clipboard), let tiff = image.tiffRepresentation,
              let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        let url = temporary("png")
        do {
            try data.write(to: url, options: .atomic)
            addImages([url])
        } catch {
            notice = "无法添加剪贴板图片"
        }
        return true
    }
    func toggleVoice() {
        if isListening { stopVoice(); return }
        voice = UUID()
        let token = voice, prefix = query
        isListening = true
        Task {
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard token == voice else { return }
            guard status == .authorized, await AVCaptureDevice.requestAccess(for: .audio) else { if token == voice { stopVoice(); notice = "请允许麦克风和语音识别权限" }; return }
            guard token == voice else { return }
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable else { stopVoice(); notice = "语音识别暂不可用"; return }
            let req = SFSpeechAudioBufferRecognitionRequest()
            request = req
            let node = engine.inputNode, format = node.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else { stopVoice(); notice = "没有可用麦克风"; return }
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in req.append(buffer) }
            tapped = true
            do { try engine.start() } catch { stopVoice(); notice = error.localizedDescription; return }
            recognition = recognizer.recognitionTask(with: req) { result, error in Task { @MainActor in
                guard token == self.voice else { return }
                if let result { self.query = [prefix, result.bestTranscription.formattedString].filter { !$0.isEmpty }.joined(separator: " ") }
                if error != nil || result?.isFinal == true { self.stopVoice(); if let error { self.notice = error.localizedDescription } }
            }}
        }
    }
    private func stopVoice() {
        voice = UUID()
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        request?.endAudio(); recognition?.cancel()
        request = nil; recognition = nil; isListening = false
    }
    func reset() {
        generation = UUID()
        stopVoice()
        recognized = [:]; images = []; query = ""; pageContext = ""; notice = ""
        for url in owned { try? FileManager.default.removeItem(at: url) }
        owned.removeAll()
    }
}
