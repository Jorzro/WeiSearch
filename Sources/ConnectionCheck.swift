import Foundation

enum ConnectionCheck {
    static func account(name:String,path:String,profile:String) async -> String {
        guard let tool = SetupTool(rawValue:name), FileManager.default.isExecutableFile(atPath:path) else { return "未找到 CLI" }
        if tool == .lark {
            switch await LarkConnection.status(path,profile:profile) {
            case .ready: return "已验证飞书文档搜索和正文读取权限。"
            case .unconfigured: return "飞书 CLI 待配置。搜索时可按提示连接飞书。"
            case .login: return "飞书账号待登录。搜索时可按提示重新连接。"
            case .missing: return "缺少文档只读权限。搜索时可按提示恢复授权。"
            case .unavailable: return "无法验证飞书账号，请检查 CLI、网络或组织权限。"
            }
        }
        let state = await FirstRunSetup.probe(tool,path:path)
        guard state.runnable else { return "CLI 无法运行" }
        if let login = state.login { return login ? "\(tool.title) 已登录" : "\(tool.title) 待登录" }
        return "\(tool.title) 可运行。请在该工具中确认账号或模型服务配置。"
    }
}
