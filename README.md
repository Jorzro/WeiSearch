# WeiSearch

WeiSearch 是一款原生 macOS 搜索工具。在一个搜索框里查找本地文件、飞书云文档和网页，选好参考资料后交给本机 Agent 创建新会话。

## 产品演示

[![WeiSearch 演示封面，点击观看视频](./media/WeiSearch-preview.jpg)](./media/WeiSearch.mp4)

[观看 43 秒演示（MP4）](./media/WeiSearch.mp4)，了解如何打开飞书原页、在访达定位文件，以及勾选资料后交给 Agent。

## 安装

**macOS 14+**

1. 在仓库顶部选择 **Code → Download ZIP**，解压后双击 `安装 WeiSearch.command`。如果 macOS 提示安装命令行工具，确认后继续。
2. 按提示完成 Agent 配置和飞书授权。首次启动会自动检测本机 Agent CLI 和 `lark-cli`，复用已就绪的工具。
3. 安装完成后，可在访达中搜索 **WeiSearch**。

也可以在解压目录打开终端，运行以下命令。

```sh
/bin/bash "安装 WeiSearch.command"
```

## 使用

1. **搜索**　按 `⌃⌥Space` 或点击悬浮球，输入关键词后回车。也可用语音、`⌘V` 粘贴图片（本地 OCR）或添加网页摘录。查询结果按飞书、本地、网页分组，各组可折叠。
2. **查看原文**　打开飞书原页，在访达定位本地文件，或预览网页并复制链接。正文可读取时，结果会显示对应摘录和命中位置。
3. **交给 Agent**　点「带入任务」可跨查询收集资料。点「去创建任务」，确认勾选的参考资料并填写要求，再点「创建并前往」打开对应的 Agent 新会话。

网页搜索需先在「系统设置 → 搜索引擎」配置供应商的 API Key 并启用。左键点击搜索框里的地球开关，右键选择本次使用的供应商。

### 使用场景

- **评审需求**　把飞书 PRD、本地评审纪要和架构图带入任务，交给 Agent 梳理要改动的接口。
- **排查错误**　粘贴报错截图，用 OCR 提取的文字查本地代码和飞书文档。需要查网页时，在搜索框输入要提交给供应商的关键词。
- **找回资料**　按主题搜索下载过的 PDF、表格或飞书记录，核对命中位置后打开原页，或在访达定位原件。

## 支持的集成

| 来源 | 实现与配置 |
| --- | --- |
| 本地文件 | 结合 Spotlight 索引与本地正文解析，覆盖常见文本、代码、PDF 和 Office 文件。可在「搜索范围」授权补充目录。 |
| 飞书云文档 | 通过本机 `lark-cli` 检索当前账号有权访问的文档。需要 `search:docs:read` 和 `docx:document:readonly` 两项只读权限。 |
| 网页搜索 | 百度千帆、Tavily、博查 Web Search 和 Brave Search 使用搜索 API，Exa 使用托管 MCP。 |
| Agent CLI | Codex、Claude Code、WorkBuddy Code CLI、OpenCode，可在「Agent 连接」切换。 |

网页搜索只向选中的供应商发送在搜索框提交的文字。OCR 文字和附件保留在当前搜索上下文，API Key 加密保存在本机。创建任务时，所选 Agent 收到任务要求和勾选的资料。

## 从源码构建

需要 Xcode 命令行工具、Node.js **22.21.0+** 及 npm。Node.js 架构需与当前 Mac 一致。

```sh
./scripts/build.sh
open dist/WeiSearch.app
```
