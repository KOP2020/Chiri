# Building Chiri / 构建 Chiri

Chiri runs local translation on Apple silicon. The desktop client builds on [Easydict](https://github.com/tisfeng/Easydict). The app runs on macOS 14 or later. These commands were tested on an M4 Mac with Xcode 27.3. Run them from the checkout root. Use a full Xcode installation with its first-launch components, plus CMake and Ninja or `uv`.

在 Apple 芯片 Mac 上完成 Xcode 首次设置。安装 CMake 和 Ninja，或让构建脚本用 `uv` 准备这两个工具。在仓库根目录运行以下命令。

## Local DMG / 本机安装包

```sh
BuildTools/LocalAI/package.sh
```

The script builds the workers, resolves the versions from `Package.resolved`, builds the Release app, signs it locally and verifies the disk image. The result is `build/distribution/Chiri - Apple Silicon.dmg`. To keep an earlier image, supply a derived data directory and a new output directory.

```sh
BuildTools/LocalAI/package.sh build/release build/distribution-next
```

安装包内有 Chiri.app 和[使用说明](user-docs/zh/LOCAL.md)。本机临时签名没有经过 Apple 公证。安装包与源码均不包含模型权重。打开应用后进入「本地 AI」下载或导入模型。升级应用后，macOS 可能需要重新确认辅助功能与录屏权限。

## Development / 开发

```sh
BuildTools/LocalAI/prepare.sh
.agents/scripts/xcode-build.sh build-for-testing CODE_SIGNING_ALLOWED=NO -packageAuthorizationProvider netrc
.agents/scripts/xcode-build.sh test-without-building CODE_SIGNING_ALLOWED=NO -packageAuthorizationProvider netrc -parallel-testing-enabled NO -testPlan Default
.agents/scripts/agent-preflight.py
```

The Xcode scheme remains `Easydict`. The build phase reads native workers from `build/localAI`. Re-run `prepare.sh` after changes to the layout worker or dependency revisions. Downloads and build intermediates for the workers live in `~/Library/Caches/Easydict/LocalDependencies`. Versions and licenses ship in `Contents/Resources/LocalLicenses`.

Debug 与 Release 的数据目录彼此独立。测试真实推理前，请在调试版的「本地 AI」导入[六种翻译权重和其余三个文件](user-docs/zh/LOCAL.md#模型和内存)。两个版本同时运行时可能会响应同一个全局快捷键。

| Configuration | Model directory |
| --- | --- |
| Release | `~/Library/Application Support/com.kop2020.EasydictLocal/models/` |
| Debug | `~/Library/Application Support/com.kop2020.EasydictLocal-debug/models/` |

```sh
.agents/scripts/xcode-build.sh test-without-building CODE_SIGNING_ALLOWED=NO -packageAuthorizationProvider netrc -parallel-testing-enabled NO \
  -testPlan LocalEnvironment \
  -only-testing:EasydictTests/LocalAIServiceTests \
  -only-testing:EasydictTests/LocalInferenceTests \
  -only-testing:EasydictTests/LocalModelFilesTests \
  -only-testing:EasydictTests/PaperLayoutTests
```

## Runtime / 运行方式

- The app loads the selected translator (Hy-MT3, Index-Translate, LMT-60 or TranslateGemma) and PaddleOCR-VL with the bundled Metal build of llama.cpp. Each worker listens on a local loopback port and accepts inference requests with a per-launch key. A lifetime pipe closes when the parent exits. PP-DocLayoutV4 uses the bundled ONNX Runtime through a separate worker.
- Queries use local translation and Apple Dictionary by default. History is off by default. Enabling optional network providers can send queries to those providers. Model downloads use pinned revisions on Hugging Face. The installer resumes at complete ranges and verifies the full SHA-256 digest before replacing a model.
- 论文翻译默认对各页做版面分析和分区识别。快速模式优先使用可用的 PDF 文字层。两个模式共用段落翻译、图片、Markdown 导出和进度保存。输出文件夹里的隐藏进度文件包含原文和译文。
- 桌面图标由 Xcode 从 `Easydict/App/Icons/Chiri.icon` 编译。单色菜单栏图标在 `Easydict/App/Assets.xcassets/menu-icon/chiri_menu_bar_icon.imageset`，由系统按明暗外观着色。
