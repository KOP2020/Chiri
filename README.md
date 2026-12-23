<img align="right" width="98" alt="" src="Easydict/App/Icons/Chiri.icon/Assets/Chiri.png">

# Chiri · 啾译

Select text on your Mac and tap **Control twice**. Chiri translates the selection in a small window beside it. For a whole paper, drop in a PDF and read each paragraph followed by its Chinese translation.

[Download for Apple silicon](https://github.com/KOP2020/Chiri/releases/latest) · [简体中文](README_ZH.md) · [Build from source](docs/local-build.md)

## Getting started

On macOS 14 or later, drag Chiri to Applications. Open **Local AI** from the menu bar and download Hy-MT3 1.8B Q4 (1.35 GB). Grant Accessibility access for selection translation. Screen Recording is only needed for screenshots. The DMG is ad hoc signed and has not been notarized by Apple.

| To translate | Action | Result |
| --- | --- | --- |
| A selection | Tap Control twice | Streaming translation |
| Typed text | ⌥A | Editable query |
| Part of the screen | ⌥S | Recognized text and translation |
| A PDF | Menu bar → Translate PDF | Bilingual Markdown and figures |

## How it works

![Chiri routes selections directly to the translator. PDF regions can use the text layer or OCR. The translator stays available between requests and unloads when idle.](docs/figures/chiri.png)

In fast mode, Chiri reads usable PDF text directly and runs OCR on regions that need it. To resume a paused paper, choose the same PDF, output folder and reading mode. Page breaks can split sentences. Check formulas and tables against the original.

Chiri runs one translation model at a time using llama.cpp and Metal. The app starts the model on demand and unloads it after ten idle minutes by default. Model files stay on disk. You can switch to Index-Translate, LMT-60 or TranslateGemma in **Local AI**.

Local translation works offline after the models are installed. Downloads come from Hugging Face. Optional online services receive the text you send to them.

## Source and license

[Chiri](https://github.com/KOP2020/Chiri) builds on [Easydict](https://github.com/tisfeng/Easydict) by tisfeng and contributors. The source is distributed under the [GNU GPL v3](LICENSE). [Model weights](docs/user-docs/zh/LOCAL.md#模型和内存) are distributed separately under their respective licenses.

[Editable figure](docs/figures/chiri.svg) · [Contributing](CONTRIBUTING.md) · [Issues](https://github.com/KOP2020/Chiri/issues)
