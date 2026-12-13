import Foundation
import UniformTypeIdentifiers

struct WebExcerpt {
    let link: URL?
    let lines: [String]

    init(_ raw: String) {
        let parts = raw.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func webURL(_ value: String) -> URL? {
            guard !value.contains(where: \.isWhitespace), let url = URL(string: value),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.host != nil else { return nil }
            return url
        }
        link = parts.lazy.compactMap(webURL).first
        lines = parts.filter { webURL($0) == nil }
    }
}

struct TaskMaterial: Identifiable {
    enum Group: String, CaseIterable, Identifiable {
        case cloud = "飞书云文档", local = "本地文件", web = "网页结果", attachments = "手动添加的资料"
        var id: Self { self }
    }

    enum ID: Hashable {
        case result(Group, String)
        case image(URL)
        case page
    }

    let id: ID
    let group: Group
    let title: String
    let detail: String
    let excerpt: String
    var hit: SearchHit? = nil
    var link: URL? = nil

    var address: String? {
        let url = link ?? image
        return url.map { $0.isFileURL ? $0.path : $0.absoluteString }
    }

    var image: URL? {
        if case let .image(url) = id { return url }
        guard let hit, hit.localNeedsPermission != true, Self.isLocalImage(hit) else { return nil }
        return hit.url
    }

    static func isLocalImage(_ hit: SearchHit) -> Bool {
        hit.url.isFileURL && UTType(filenameExtension: hit.url.pathExtension)?.conforms(to: .image) == true
    }

    static func group(for hit: SearchHit) -> Group {
        hit.isWeb == true ? .web : hit.isCloud ? .cloud : .local
    }

    static func id(for hit: SearchHit) -> ID {
        .result(group(for: hit), hit.id)
    }

    private static func brief(_ value: String, limit: Int) -> String {
        let text = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    static func collect(_ hits: [SearchHit], images: [URL], page: String, imageTitle: (URL) -> String) -> [Self] {
        var seen = Set<ID>()
        let sources = hits.compactMap { hit -> Self? in
            let group = group(for: hit)
            let id = id(for: hit)
            guard seen.insert(id).inserted else { return nil }
            let detail = group == .web ? (hit.url.host ?? hit.location) : hit.location
            return Self(id: id, group: group, title: hit.title, detail: detail,
                        excerpt: brief(hit.snippet, limit: 220), hit: hit, link: hit.url)
        }
        let pictures = images.map { url in
            Self(id: .image(url), group: .attachments, title: imageTitle(url), detail: "图片", excerpt: "")
        }
        let web = WebExcerpt(page)
        guard !web.lines.isEmpty || web.link != nil else { return sources + pictures }
        let pageItem = Self(id: .page, group: .attachments, title: web.lines.isEmpty ? "网页链接" : "网页摘录",
                            detail: web.link?.host ?? "", excerpt: brief(web.lines.joined(separator: " "), limit: 320),
                            link: web.link)
        return sources + pictures + [pageItem]
    }

    private enum ReferenceGroup: String, CaseIterable {
        case cloud = "飞书云文档", local = "本地文件", images = "图片", web = "网页链接", excerpt = "手动摘录"
    }

    private var referenceGroup: ReferenceGroup {
        switch group {
        case .cloud: return .cloud
        case .local: return hit.map(Self.isLocalImage) == true ? .images : .local
        case .web: return .web
        case .attachments:
            if case .image = id { return .images }
            return excerpt.isEmpty ? .web : .excerpt
        }
    }

    static func prompt(requirement: String, materials: [Self], topic: String = "") -> String {
        guard !materials.isEmpty else { return requirement }
        let grouped = Dictionary(grouping: materials, by: \.referenceGroup)
        let references = ReferenceGroup.allCases.compactMap { group -> String? in
            guard let groupMaterials = grouped[group] else { return nil }
            var includedAddresses = Set<String>()
            let entries = groupMaterials.compactMap { material -> String? in
                let address = material.address
                if group != .excerpt, let address, !includedAddresses.insert(address).inserted { return nil }
                let title = Self.brief(material.title, limit: 140)
                let label = address.map { title + " — " + ($0.contains(where: \.isNewline) ? String(reflecting: $0) : $0) } ?? title
                return group == .excerpt ? "- " + label + "\n  " + material.excerpt : "- " + label
            }
            return ([group.rawValue] + entries).joined(separator: "\n")
        }
        let topic = brief(topic, limit: 160)
        var sections = requirement.isEmpty ? [] : ["任务要求\n" + requirement]
        if !topic.isEmpty && !requirement.localizedCaseInsensitiveContains(topic) {
            sections.append("检索主题\n" + topic)
        }
        sections.append("参考资料（仅供查阅）\n" + references.joined(separator: "\n\n"))
        return sections.joined(separator: "\n\n")
    }
}
