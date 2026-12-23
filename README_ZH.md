<img align="right" width="98" alt="" src="Easydict/App/Icons/Chiri.icon/Assets/Chiri.png">

# 啾译 · Chiri

在 Mac 上选中一段文字，**连按两次 Control**，译文就会出现在选区旁边。读论文时，把 PDF 拖进啾译，每段原文下面都会附上中文译文。

[下载 Apple 芯片版](https://github.com/KOP2020/Chiri/releases/latest) · [使用说明](docs/user-docs/zh/LOCAL.md) · [从源码构建](docs/local-build.md) · [English](README.md)

## 第一次使用

需要 Apple 芯片和 macOS 14 或更高版本。把啾译拖进「应用程序」，从菜单栏打开「本地 AI」，下载混元 Hy-MT3 1.8B Q4（1.35 GB）。划词需要辅助功能权限，截图才需要录屏权限。安装包使用本机临时签名，未经 Apple 公证。

| 翻译内容 | 操作 | 结果 |
| --- | --- | --- |
| 选中的文字 | 连按两次 Control | 弹窗逐步显示译文 |
| 手动输入 | ⌥A | 可编辑的查询窗口 |
| 屏幕上的一块区域 | ⌥S | 识别文字并翻译 |
| 整篇论文 | 菜单栏 → 论文翻译 | 段落双语 Markdown 和插图 |

## 工作原理

![划词直接翻译，PDF 分区后读取文字或执行 OCR。翻译模型可复用，空闲后自动卸载。](docs/figures/chiri.png)

论文快速模式按区域读取 PDF 文字层，读不准的部分再用 OCR。暂停后，选择相同的 PDF、输出目录和解析方式即可续译。跨页句子可能断开，公式和表格建议对照原文核实。

啾译用 llama.cpp 和 Metal 在本机推理。翻译时只加载所选的一个翻译模型，默认空闲十分钟后释放内存，模型文件保留在磁盘上。在「本地 AI」中还可以选择 B 站 Index-Translate、小牛 LMT-60 和 Google TranslateGemma。

模型从 Hugging Face 下载，装好后可以断网使用。主动启用在线服务时，相应内容会发送给服务商。

## 来源与许可

啾译基于 tisfeng 和其他贡献者开发的 [Easydict](https://github.com/tisfeng/Easydict)，源码按 [GNU GPL v3](LICENSE) 发布。[模型权重](docs/user-docs/zh/LOCAL.md#模型和内存)单独下载，适用各自的许可条款。

[架构图源文件](docs/figures/chiri.svg) · [参与开发](CONTRIBUTING.md) · [报告问题](https://github.com/KOP2020/Chiri/issues)
