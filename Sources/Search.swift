import Foundation
import PDFKit
import Vision

private struct SearchPart {
    let location: String
    let text: String
}
private actor FileSearchIndex {
    static let shared = FileSearchIndex()
    struct Entry {
        var stamp: Date?
        var size: Int?
        var parts: [SearchPart]
        var cost: Int
        var access: UInt64
        var usedOCR: Bool
    }
    private var cache: [URL: Entry] = [:]
    private var bytes = 0
    private var access: UInt64 = 0
    func read(_ url: URL, useOCR: Bool) throws -> [SearchPart] {
        try Task.checkCancellation()
        let meta = try url.resourceValues(forKeys: [.contentModificationDateKey,.fileSizeKey])
        access &+= 1
        if let e = cache[url], e.stamp == meta.contentModificationDate, e.size == meta.fileSize, e.usedOCR || !useOCR { cache[url]?.access = access; return e.parts }
        let parts = try extract(url,useOCR:useOCR)
        try Task.checkCancellation()
        if let old = cache.removeValue(forKey:url) { bytes -= old.cost }
        let cost = parts.reduce(256) { $0 + 96 + $1.text.utf8.count + $1.location.utf8.count }
        guard cost <= 4_000_000 else { return parts }
        while bytes + cost > 32_000_000 || cache.count >= 2048 {
            guard let oldest = cache.min(by:{$0.value.access < $1.value.access}), let removed = cache.removeValue(forKey:oldest.key) else { break }
            bytes -= removed.cost
        }
        bytes += cost
        cache[url] = Entry(stamp: meta.contentModificationDate,size: meta.fileSize,parts: parts,cost:cost,access:access,usedOCR:useOCR)
        return parts
    }
    private func extract(_ url: URL,useOCR: Bool) throws -> [SearchPart] {
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard let pdf = PDFDocument(url: url), !pdf.isLocked else { throw CocoaError(.fileReadNoPermission) }
            return (0..<min(pdf.pageCount,120)).compactMap { i in
                guard !Task.isCancelled, let page = pdf.page(at:i) else { return nil }
                var s = page.string ?? ""
                var label = "第 \(i+1) 页"
                if useOCR && i < 12 && s.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    let img = page.thumbnail(of:NSSize(width:1400,height:1800),for:.mediaBox)
                    if let cg = img.cgImage(forProposedRect:nil,context:nil,hints:nil) {
                        let req = VNRecognizeTextRequest()
                        req.recognitionLanguages = ["zh-Hans","en-US"]
                        try? VNImageRequestHandler(cgImage:cg).perform([req])
                        s = (req.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:"\n")
                        label += " OCR"
                    }
                }
                return SearchPart(location:label,text:s)
            }
        case "docx","xlsx","pptx":
            return try SearchOffice.parts(url).map { SearchPart(location:$0.0,text:$0.1) }
        default:
            let data = try Data(contentsOf:url)
            guard let s = String(data:data,encoding:.utf8) ?? String(data:data,encoding:.utf16) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            return s.components(separatedBy:"\n").enumerated().compactMap { i,line in line.isEmpty ? nil : SearchPart(location:"第 \(i+1) 行",text:line) }
        }
    }
}
enum WidgetSearch {
    private typealias Ranked = [(Int,SearchHit)]
    private typealias Publish = @Sendable (Ranked,[String]) async -> Void

    private actor Results {
        var local = [String:(Int,SearchHit)]()
        var cloud: Ranked = []
        var notices = Set<String>()
        var cloudIssue: CloudAccessIssue?
        var cloudNotices: [String] = []
        var cloudState: SearchSourceState
        var localState: SearchSourceState = .searching
        var revision = 0

        init(cloudEnabled:Bool) {
            cloudState = cloudEnabled ? .searching : .hidden
        }

        func appendLocal(_ hits:Ranked, _ messages:[String]) {
            for (score,hit) in hits {
                if let (previous,oldHit) = local[hit.id],
                   previous > score || (previous == score && (!oldHit.snippet.isEmpty ||
                   (oldHit.localNeedsPermission != true && hit.localNeedsPermission == true))) { continue }
                local[hit.id] = (score,hit)
            }
            notices.formUnion(messages)
            if local.count > 180 {
                let retained = local.values.sorted(by:WidgetSearch.precedes).prefix(120)
                local = Dictionary(uniqueKeysWithValues:retained.map { ($0.1.id,$0) })
            }
            revision += 1
        }

        func finishLocal() {
            localState = .finished
            revision += 1
        }

        func finishCloud(_ hits:Ranked,_ messages:[String],issue:CloudAccessIssue?) {
            cloud = Array(hits.sorted(by:WidgetSearch.precedes).prefix(SearchCloud.pageSize))
            cloudNotices = Array(Set(messages)).sorted()
            cloudIssue = issue
            cloudState = .finished
            revision += 1
        }

        func batch() -> SearchBatch {
            let cloudSlots = cloudState == .searching ? SearchCloud.pageSize : cloud.count
            let localHits = local.values.sorted(by:WidgetSearch.precedes).prefix(60-cloudSlots)
            let visible = (cloud + localHits).sorted(by:WidgetSearch.precedes)
            return SearchBatch(hits:visible.map { $0.1 },notices:notices.sorted(),cloudIssue:cloudIssue,
                               cloudNotices:cloudNotices,cloudState:cloudState,localState:localState,revision:revision)
        }
    }

    private static func precedes(_ lhs:(Int,SearchHit), _ rhs:(Int,SearchHit)) -> Bool {
        lhs.0 == rhs.0 ? lhs.1.id < rhs.1.id : lhs.0 > rhs.0
    }
    private static let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    private static let protectedFolders = Set(["Desktop","Downloads","Documents","Music","Pictures","Movies","Library"])
    private static func needsPermission(_ file:URL) -> Bool {
        let path = file.standardizedFileURL.path
        if path.hasPrefix("/Volumes/") || path.hasPrefix("/Network/") { return true }
        if path == home.path { return false }
        let homePrefix = home.path + "/"
        if path.hasPrefix(homePrefix) {
            let root = path.dropFirst(homePrefix.count).split(separator:"/").first.map(String.init)
            return root.map(protectedFolders.contains) ?? false
        }
        return path.hasPrefix("/Users/") && path != "/Users/Shared" && !path.hasPrefix("/Users/Shared/")
    }
    private static let contentExtensions = Set("txt md markdown csv json pdf docx xlsx pptx log swift ts tsx js jsx mjs cjs py html htm css scss sass less yaml yml toml sh bash zsh c h cpp hpp m mm rs go java kt rb sql vue svelte xml ini conf".components(separatedBy:" "))
    private static let skippedDirs = Set(["node_modules","DerivedData","vendor","dist","build","target","Pods","__pycache__"])
    private static let fileKeys: Set<URLResourceKey> = [.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey]

    static func run(query:String, context:[String] = [], roots:[URL], cloud:Bool, larkOverride:String, larkProfile:String = "",
                    folderBookmarks:[String:Data] = [:], onCloudKeyword: @MainActor @Sendable (String) -> Void,
                    refreshBookmark:(@Sendable (String,Data) async -> Void)? = nil,
                    onPartial:(@Sendable (SearchBatch) async -> Void)? = nil) async -> SearchBatch {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !Task.isCancelled, !q.isEmpty else { return SearchBatch(hits:[],notices:[]) }
        // Reuse the background parse for the supplement button, even in local-only mode.
        let intent = SearchQuery(q, context: context)
        await onCloudKeyword(String(intent.cloudKeyword.prefix(30)))
        guard !Task.isCancelled else { return SearchBatch(hits:[],notices:[]) }
        let results = Results(cloudEnabled:cloud)
        let emit: @Sendable () async -> Void = {
            if let onPartial, !Task.isCancelled { await onPartial(results.batch()) }
        }
        let publish: Publish = { hits,notices in
            guard !Task.isCancelled, !hits.isEmpty || !notices.isEmpty else { return }
            await results.appendLocal(hits,notices)
            await emit()
        }
        await withTaskGroup(of:Void.self) { group in
            group.addTask {
                await findLocal(roots,intent,folderBookmarks:folderBookmarks,refreshBookmark:refreshBookmark,publish:publish)
                await results.finishLocal()
                await emit()
            }
            if cloud {
                group.addTask {
                    guard !Task.isCancelled else { return }
                    let larkPath = InstalledTool.resolve("lark-cli", override: larkOverride)
                    guard !Task.isCancelled else { return }
                    let batch = SearchCloud.find(intent,larkPath,profile:larkProfile)
                    let hits = batch.hits.map { (intent.score($0.title)*2 + intent.score($0.title + "\n" + $0.snippet), $0) }
                    await results.finishCloud(hits,batch.notices,issue:batch.cloudIssue)
                    await emit()
                }
            }
        }
        return await results.batch()
    }

    private static func findLocal(_ roots:[URL], _ query:SearchQuery, folderBookmarks:[String:Data],
                                  refreshBookmark:(@Sendable (String,Data) async -> Void)?, publish:@escaping Publish) async {
        await withTaskGroup(of:Void.self) { group in
            group.addTask { await spotlight(query,publish:publish) }
            let paths = [home.appendingPathComponent("Developer",isDirectory:true),home,URL(fileURLWithPath:"/Users/Shared",isDirectory:true)]
            group.addTask { await scan(paths,query,mode:.names,publish:publish) }
            group.addTask { await scan(paths,query,mode:.contents,publish:publish) }
            if !roots.isEmpty {
                group.addTask {
                    for path in roots {
                        if Task.isCancelled { return }
                        let key = path.standardizedFileURL.path
                        if let bookmark = folderBookmarks[key] {
                            var stale = false
                            if let folder = try? URL(resolvingBookmarkData:bookmark,options:[.withSecurityScope,.withoutUI,.withoutMounting],
                                                     relativeTo:nil,bookmarkDataIsStale:&stale),
                               folder.startAccessingSecurityScopedResource() {
                                defer { folder.stopAccessingSecurityScopedResource() }
                                if stale, let refreshBookmark,
                                   let updated = try? folder.bookmarkData(options:[.withSecurityScope,.securityScopeAllowOnlyReadAccess],
                                                                          includingResourceValuesForKeys:nil,relativeTo:nil) {
                                    await refreshBookmark(key,updated)
                                }
                                await scan([folder],query,mode:.supplemental,authorized:true,publish:publish)
                            } else {
                                await publish([],["补充目录「\(path.lastPathComponent)」的访问已失效，可在设置中重新选择。"])
                            }
                        } else if !needsPermission(path.resolvingSymlinksInPath()) {
                            await scan([path],query,mode:.supplemental,publish:publish)
                        }
                    }
                }
            }
        }
    }

    private static func spotlight(_ query:SearchQuery,publish:Publish) async {
        let entries = query.indexTerms.map { term in
            term.replacingOccurrences(of:"\\",with:"\\\\")
                .replacingOccurrences(of:"\"",with:"\\\"")
                .replacingOccurrences(of:"*",with:"\\*")
                .replacingOccurrences(of:"?",with:"\\?")
                .replacingOccurrences(of:"\0",with:"")
        }.filter { !$0.isEmpty }
        guard !entries.isEmpty else { return }
        let selector = entries.map { term in
            "(kMDItemFSName == \"*\(term)*\"cd || kMDItemTextContent == \"*\(term)*\"cd)"
        }.joined(separator:" && ")
        guard let raw = try? SearchProcess.run("/usr/bin/mdfind",["-0","-literal",selector],limit:5_000_000,seconds:5)
        else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let library = home+"/Library/"
        var hits = Ranked(), seen = Set<URL>()
        var parsed = 0
        for record in raw.split(separator:0) {
            if Task.isCancelled { return }
            let path = String(decoding:record,as:UTF8.self)
            guard path.hasPrefix("/Users/") || path.hasPrefix("/Volumes/") || path.hasPrefix(home+"/"),
                  !path.hasPrefix(library) || path.hasPrefix(library+"CloudStorage/") || path.hasPrefix(library+"Mobile Documents/") else { continue }
            let file = URL(fileURLWithPath:path).standardizedFileURL
            guard !file.pathComponents.contains(where:{ $0.hasPrefix(".") && $0 != "." }),
                  !file.pathComponents.contains(where:{ $0.hasSuffix(".app") || skippedDirs.contains($0) }),
                  seen.insert(file).inserted else { continue }
            let title = query.score(file.lastPathComponent)*2
            if needsPermission(file) {
                hits.append(makeHit(file,titleScore:title,part:nil,bodyScore:0,indexed:true,permissionNeeded:true))
                if hits.count >= 40 { await publish(hits,[]); hits.removeAll(keepingCapacity:true) }
                continue
            }
            guard let values = try? file.resourceValues(forKeys:fileKeys), values.isRegularFile == true,
                  values.isSymbolicLink != true, FileManager.default.isReadableFile(atPath:file.path) else { continue }
            if parsed < 80 && canReadContents(file,values) && !path.hasPrefix(library) {
                if title > 0 { hits.append(makeHit(file,titleScore:title,part:nil,bodyScore:0)) }
                if !hits.isEmpty { await publish(hits,[]); hits.removeAll(keepingCapacity:true) }
                parsed += 1
                do {
                    if let part = try await bestPart(file,query,ocr:false) {
                        hits.append(makeHit(file,titleScore:title,part:part.1,bodyScore:part.0,terms:query.excerptTerms))
                    }
                } catch {
                    if Task.isCancelled { return }
                    if title == 0 { hits.append(makeHit(file,titleScore:title,part:nil,bodyScore:0,indexed:true)) }
                }
            } else {
                hits.append(makeHit(file,titleScore:title,part:nil,bodyScore:0,indexed:true))
            }
            if hits.count >= 40 { await publish(hits,[]); hits.removeAll(keepingCapacity:true) }
        }
        await publish(hits,[])
    }

    private static func canReadContents(_ file:URL,_ values:URLResourceValues) -> Bool {
        contentExtensions.contains(file.pathExtension.lowercased())
            && (values.fileSize ?? Int.max) <= 8_000_000
            && (values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current || values.ubiquitousItemDownloadingStatus == .downloaded)
    }

    private enum ScanMode { case names, contents, supplemental }

    private static func scan(_ roots:[URL],_ query:SearchQuery,mode:ScanMode,authorized:Bool = false,publish:Publish) async {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL
        let homeChildren = protectedFolders.union(["Developer","Library","Applications"])
        var unreadable = 0
        var hits = Ranked()
        var published = ProcessInfo.processInfo.systemUptime
        let supplemental = mode == .supplemental

        let keys: [URLResourceKey] = [.isDirectoryKey,.isRegularFileKey,.isPackageKey,.isSymbolicLinkKey,.fileSizeKey]
        var level = roots.map { $0.standardizedFileURL }
        while !level.isEmpty {
            var next = [URL]()
            for directory in level {
                if Task.isCancelled { return }
                if !authorized && needsPermission(directory) { continue }
                guard let entries = try? fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles]) else {
                    if supplemental { unreadable += 1 }
                    continue
                }
                for file in entries {
                    if Task.isCancelled { return }
                    if file.hasDirectoryPath {
                        if skippedDirs.contains(file.lastPathComponent) || (!supplemental && directory == home && homeChildren.contains(file.lastPathComponent)) { continue }
                        if let meta = try? file.resourceValues(forKeys:[.isPackageKey,.isSymbolicLinkKey]), meta.isPackage != true, meta.isSymbolicLink != true {
                            next.append(file)
                        }
                        continue
                    }
                    let title = mode == .contents ? 0 : query.score(file.lastPathComponent)*2
                    if mode == .names && title == 0 { continue }
                    if mode == .contents && !contentExtensions.contains(file.pathExtension.lowercased()) { continue }
                    guard let meta = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]), meta.isRegularFile == true,
                          meta.isSymbolicLink != true, fm.isReadableFile(atPath:file.path) else { continue }
                    var match = false
                    if mode != .names, let values = try? file.resourceValues(forKeys:[.fileSizeKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey]),
                       canReadContents(file,values), let part = try? await bestPart(file,query,ocr:supplemental) {
                        hits.append(makeHit(file,titleScore:query.score(file.lastPathComponent)*2,part:part.1,bodyScore:part.0,terms:query.excerptTerms))
                        match = true
                    }
                    if !match && title > 0 { hits.append(makeHit(file,titleScore:title,part:nil,bodyScore:0)) }
                    if !hits.isEmpty {
                        let now = ProcessInfo.processInfo.systemUptime
                        if hits.count >= 40 || now-published >= 0.16 {
                            await publish(hits,[]); hits.removeAll(keepingCapacity:true); published = now
                        }
                    }
                }
                if !hits.isEmpty { await publish(hits,[]); hits.removeAll(keepingCapacity:true) }
            }
            level = next
        }
        await publish(hits,unreadable > 0 ? ["补充目录中有 \(unreadable) 项读取失败。"] : [])
    }

    private static func bestPart(_ file:URL,_ query:SearchQuery,ocr:Bool) async throws -> (Int,SearchPart)? {
        let parts = try await FileSearchIndex.shared.read(file,useOCR:ocr)
        let title = file.deletingPathExtension().lastPathComponent
        let titleRelevance = query.score(title)
        var best: (Int,SearchPart)?
        for part in parts {
            let direct = query.score(part.text)
            let relevance = direct > 0 ? direct : query.score(title + "\n" + part.text) - titleRelevance
            if relevance > (best?.0 ?? 1) { best = (relevance,part) }
        }
        return best
    }

    private static func makeHit(_ file:URL,titleScore:Int,part:SearchPart?,bodyScore:Int,terms:[String] = [],indexed:Bool = false,permissionNeeded:Bool = false) -> (Int,SearchHit) {
        let standardized = file.standardizedFileURL
        let indexedBody = indexed && titleScore == 0
        let location = part?.location ?? (indexedBody ? "Spotlight 正文匹配" : "文件名")
        let hit = SearchHit(id:standardized.absoluteString,title:file.lastPathComponent,
                            snippet:part.map { excerpt($0.text,terms) } ?? "",location:location,url:standardized,isCloud:false,localNeedsPermission:permissionNeeded)
        return (max(1,titleScore+bodyScore),hit)
    }
    static func excerpt(_ s:String,_ terms:[String]) -> String {
        let start = terms.compactMap{s.range(of:$0,options:.caseInsensitive)?.lowerBound}.first ?? s.startIndex
        let from = s.index(start,offsetBy:-45,limitedBy:s.startIndex) ?? s.startIndex
        return String(s[from...].prefix(220))
    }
}
