# WeiSearch

WeiSearch 是一个用 Swift、AppKit 和 SwiftUI 构建的 macOS 搜索工具。它在同一个界面中检索本地文件、飞书云文档和网页，并将用户选中的结果交给本机 Agent CLI 创建会话。

## 安装

最低部署目标为 **macOS 14**。已在 Apple 芯片的 **macOS 26.5** 上验证构建、安装和启动。

1. 在 GitHub 仓库顶部选择 **Code → Download ZIP**，解压后双击 `安装 WeiSearch.command`。
2. 如果 macOS 提示安装 Xcode 命令行工具，确认安装。脚本会检查工具链、按需下载并校验 Node.js、编译应用，然后注册并打开 `WeiSearch.app`。
3. 以后在访达搜索 **WeiSearch**，或从「应用程序」打开。脚本会显示实际安装路径，通常是 `/Applications` 或 `~/Applications`。

也可以通过终端执行同一安装入口。在解压目录运行：

```sh
/bin/bash "安装 WeiSearch.command"
```

首次启动会先检测本机的 Agent 和 `lark-cli`。应用会复用可用的工具，对缺少的工具询问是否安装，再引导完成 Agent 配置和飞书授权。准备好至少一个 Agent 和飞书连接后即可进入搜索。

## 使用

- **搜索**　按 `⌃⌥Space` 或点击悬浮球，输入查询后按回车。飞书、本地和网页分别显示结果、进度与错误。快捷键可在设置中更改。
- **网页**　在「系统设置 → 搜索引擎」配置供应商的 API Key 并启用。点击地球开关，右键选择供应商。每次查询调用一家。设置里的「测试」发起一次公开词搜索，可能使用供应商额度。
- **交给 Agent**　在结果或预览中点「带入任务」，到任务页勾选资料并填写要求。WeiSearch 将要求和所选资料交给 Codex、Claude Code、WorkBuddy Code CLI 或 OpenCode，再打开对应的新会话。

## 检索与集成

| 来源 | 实现 | 访问范围 |
| --- | --- | --- |
| 本地文件 | 结合 Spotlight 索引与本地文件读取，按查询主题和匹配位置排序 | 当前用户可读取的文件。可在「搜索范围」授权补充目录。 |
| 飞书云文档 | 通过 `lark-cli` 检索文档，按需获取正文节选和段落链接 | 飞书账号已有的文档访问权限。需要 `search:docs:read` 和 `docx:document:readonly`。 |
| 网络搜索 | 百度千帆、Tavily、博查和 Brave Search 走 HTTPS API，Exa 走托管 MCP | 需要对应搜索服务可用的 API Key 和额度。百度千帆需开通搜索资源，Brave Key 需属于 Search 方案。 |

`Sources/` 包含 AppKit 窗口、SwiftUI 界面、查询解析、本地与飞书检索，以及 Agent CLI 生命周期管理。`WebSearchMCP/` 包含运行于 Node.js 的网页供应商适配器。`Resources/` 存放 macOS Bundle 元数据、图标和签名权限。

### 数据边界

- 网站搜索只发送用户提交的输入框文本。截图 OCR、网页摘录和本地文件不会被合并进网页请求。
- 本地检索在 Mac 上运行。飞书检索使用飞书 CLI。创建任务时，所选资料会交给当前 Agent，并受该 Agent 的账号与数据设置约束。
- API Key 存在 macOS 登录钥匙串，或由支持 Secure Enclave 的 Mac 在本机加密保存。

## 开发与构建

直接构建需要 Xcode 命令行工具、Node.js **22.21.0+**（需支持 `--use-env-proxy`）和 npm。Node.js 架构需与当前构建目标一致。构建按 `package-lock.json` 安装网页适配器依赖，并将 Node.js 和 npm 打包进应用，用于网页搜索及按需安装 CLI。

```sh
./scripts/build.sh
open dist/WeiSearch.app
```

默认应用使用本机 ad hoc 签名。从源码本机安装无需 Apple Developer Program 会员。为其他 Mac 构建签名并公证的应用时，可设置 `WEISEARCH_DEVELOPER_ID`（Developer ID Application 证书名称）和 `WEISEARCH_NOTARY_PROFILE`（预先配置的 `notarytool` 钥匙串配置名）后运行同一构建脚本。
