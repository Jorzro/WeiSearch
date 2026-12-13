import Foundation

enum CloudAccessIssue: Sendable {
    case installation, signIn, textPermission, searchPermission
    var message: String {
        switch self {
        case .installation: return "飞书 CLI 无法运行，请重新安装后继续云文档搜索。"
        case .signIn: return "飞书登录已失效，请重新连接。"
        case .textPermission: return "飞书正文读取权限已失效。文档链接仍可查看。"
        case .searchPermission: return "缺少飞书云文档搜索权限。"
        }
    }
    var action: String { self == .installation ? "修复飞书连接" : "恢复飞书授权" }
}

enum SearchCloud {
    static let pageSize = 6
    static func find(_ query:SearchQuery,_ path:String,profile:String) -> SearchBatch {
        var hits = [SearchHit](), notes = [String](), seen = Set<URL>()
        var issue: CloudAccessIssue?
        let executable = InstalledTool.runtimePath(path)
        guard FileManager.default.isExecutableFile(atPath:executable) else { return SearchBatch(hits:[],notices:[],cloudIssue:.installation) }
        func dictionaries(_ v:Any) -> [[String:Any]] {
            if let d = v as? [String:Any] { return [d] + d.values.flatMap(dictionaries) }
            if let a = v as? [Any] { return a.flatMap(dictionaries) }
            return []
        }
        func json(_ args:[String]) throws -> [[String:Any]] {
            let data = try SearchProcess.run(executable,LarkConnection.arguments(args + ["--as","user"],profile:profile))
            let object = try JSONSerialization.jsonObject(with:data)
            if let root = object as? [String:Any], root["ok"] as? Bool == false,
               let err = root["error"] as? [String:Any] {
                let tag = err["subtype"] as? String ?? ""
                if tag.contains("missing_scope") { throw SearchCommandError.missingScope }
                if tag == "not_configured" || err["type"] as? String == "authentication" { throw SearchCommandError.unauthorized }
                throw SearchCommandError.failure
            }
            return dictionaries(object)
        }
        let key = query.cloudKeyword
        do {
            let payload = try json(["drive","+search","--query",String(key.prefix(30)),"--page-size",String(pageSize)])
            guard let records = payload.compactMap({ $0["results"] as? [[String:Any]] }).first else { throw CocoaError(.fileReadCorruptFile) }
            for d in records {
                let meta = d["result_meta"] as? [String:Any] ?? [:]
                guard let link = (meta["url"] ?? d["url"]) as? String,let url = URL(string:link),url.scheme == "https",seen.insert(url).inserted else { continue }
                let title = ((d["title_highlighted"] ?? d["title"] ?? meta["title"]) as? String ?? "飞书文档").replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
                var snippet = "", location = "飞书搜索结果", destination = url
                if link.contains("/wiki/") || link.contains("/docx/") {
                    do {
                        let response = try json(["docs","+fetch","--doc",link,"--doc-format","xml","--detail","with-ids","--scope","keyword","--keyword",key])
                        let content = response.compactMap{$0["content"] as? String}.first ?? ""
                        let xml = try XMLDocument(xmlString:"<result>" + content.replacingOccurrences(of:#"<\?xml[^>]*\?>"#,with:"",options:.regularExpression) + "</result>",options:[.nodeLoadExternalEntitiesNever])
                        let nodes = try xml.nodes(forXPath:"//*[@id or @top-block-id] | //p | //h1 | //h2 | //h3 | //li")
                        if let node = nodes.reversed().first(where:{ ($0.stringValue ?? "").localizedCaseInsensitiveContains(key) }) as? XMLElement {
                            snippet = WidgetSearch.excerpt(node.stringValue ?? "",query.excerptTerms)
                            location = "飞书正文 · 原文节选"
                            var ancestor:XMLElement? = node
                            while let element = ancestor {
                                if let anchor = (element.attribute(forName:"id") ?? element.attribute(forName:"top-block-id"))?.stringValue, !anchor.isEmpty,
                                   var components = URLComponents(url:url,resolvingAgainstBaseURL:false) {
                                    components.fragment = anchor
                                    destination = components.url ?? url
                                    location = "飞书正文 · 段落"
                                    break
                                }
                                ancestor = element.parent as? XMLElement
                            }
                        }
                    } catch SearchCommandError.missingScope {
                        if issue == nil { issue = .textPermission }
                    } catch SearchCommandError.unauthorized {
                        issue = .signIn
                    } catch { notes.append("部分飞书正文读取失败，仍可打开飞书原页。") }
                }
                hits.append(SearchHit(id:link,title:title,snippet:snippet,location:location,url:destination,isCloud:true))
            }
        } catch SearchCommandError.missingScope { issue = .searchPermission }
        catch SearchCommandError.timeout { notes.append("飞书搜索超时，请稍后重试。") }
        catch SearchCommandError.unauthorized { issue = .signIn }
        catch SearchCommandError.forbidden { notes.append("飞书拒绝了当前用户的搜索请求。") }
        catch { notes.append("飞书搜索失败，请检查网络和 lark-cli 配置。") }
        return SearchBatch(hits:hits,notices:notes,cloudIssue:issue)
    }
}
