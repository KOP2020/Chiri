<img align="right" width="98" alt="" src="Easydict/App/Icons/Chiri.icon/Assets/Chiri.png">

# Chiri

Chiri（啾译）是一款开源的 macOS 翻译应用，翻译模型在本机运行。

[下载 Apple 芯片版](https://github.com/KOP2020/Chiri/releases/latest) · [使用说明](docs/user-docs/zh/LOCAL.md) · [从源码构建](docs/local-build.md) · [English](README.md)

## 为什么做 Chiri

读论文时，我习惯用 Bob 划词翻译。选中一句话，连按两下 Control，看一眼译文就能接着读。只是我在 Bob 里用的翻译 API 偶尔响应很慢，有时还会报错。

试过[译灵驼](https://github.com/lzqwebsoft/LinguaAlpaca)等离线工具后，我仍觉得 Bob 的划词最顺手。我想在本地保留这套操作，又不必在读论文前启动推理服务，读完后再手动释放内存。

于是我在 [Easydict](https://github.com/tisfeng/Easydict) 的基础上做了 Chiri。应用自带推理引擎，选好模型下载一次，以后就能直接划词。模型的加载和卸载都由 Chiri 负责。

## 快速开始

需要 Apple 芯片和 macOS 14 或更高版本。将 Chiri 拖入「应用程序」，从菜单栏打开「本地 AI」，下载默认的混元 Hy-MT3 1.8B Q4（约 1.35 GB），即可离线翻译。

| 功能 | 默认操作 |
| --- | --- |
| 划词翻译 | 选中文字，连按两次 Control |
| 输入翻译 | ⌥A |
| 截图翻译 | ⌥S |
| 论文翻译 | 从菜单栏打开「论文翻译」，拖入 PDF |

划词后，译文默认显示在选区附近。即使移开鼠标再按快捷键，也能就近看译文。

跨应用划词需要辅助功能权限，截图需要录屏权限。输入和论文翻译无需这两项权限。安装包采用本机临时签名，未经 Apple 公证。

## 工作原理

![划词直接送入翻译模型。论文按版面分区，从文字层或 OCR 获取原文，输出双语 Markdown。](docs/figures/chiri.png)

Chiri 通过 llama.cpp 和 Metal 在 Mac 上推理。首次翻译时加载模型，连续划词时直接复用。默认空闲 10 分钟后，Chiri 会自动卸载模型，释放内存。你可以在「本地 AI」里调整时长，也可以切换到 Index-Translate、LMT-60 或 TranslateGemma。

Chiri 用 PaddleOCR-VL 识别截图。翻译论文时，Chiri 先分析版面，再按阅读顺序将原文、译文和插图写入双语 Markdown。对于文字可选的 PDF，可以用「快速」模式优先读取文字层。论文翻译支持暂停和续译，期间优先处理划词请求。公式和表格请对照原文核实。

模型从 Hugging Face 下载。使用本地模型时，待译内容留在 Mac 上。若启用在线翻译服务，相应内容会发给服务商。

## 来源与许可

Chiri 基于 tisfeng 和其他贡献者开发的 [Easydict](https://github.com/tisfeng/Easydict)，源码按 [GNU GPL v3](LICENSE) 发布。[模型权重](docs/user-docs/zh/LOCAL.md#模型和内存)单独下载，适用各自的许可条款。

[架构图源文件](docs/figures/chiri.svg) · [参与开发](CONTRIBUTING.md) · [报告问题](https://github.com/KOP2020/Chiri/issues)
