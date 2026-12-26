<img align="right" width="98" alt="" src="Easydict/App/Icons/Chiri.icon/Assets/Chiri.png">

# Chiri

An open-source macOS translation app powered by local models.

[Download for Apple silicon](https://github.com/KOP2020/Chiri/releases/latest) · [简体中文](README_ZH.md) · [Build from source](docs/local-build.md)

## Motivation

I used Bob to translate passages while reading papers. I could select a sentence, tap Control twice and glance at the translation without losing my place. Occasionally the translation API I used would stall or return an error.

After trying [LinguaAlpaca](https://github.com/lzqwebsoft/LinguaAlpaca) and other offline tools, I still preferred Bob’s shortcut. I wanted to keep it without having to start an inference service before reading or unload a model afterwards.

I built Chiri on [Easydict](https://github.com/tisfeng/Easydict). The inference engine ships with the app. Once you’ve downloaded a model, you can translate a selection straight away. Chiri takes care of loading and unloading the model.

## Getting started

Chiri requires an Apple silicon Mac running macOS 14 or later. Drag Chiri to Applications, open **Local AI** from the menu bar and download the default Hy-MT3 1.8B Q4 model (about 1.35 GB). You can now translate text offline.

| Task | Default shortcut or menu item |
| --- | --- |
| Translate a selection | Select text and tap Control twice |
| Type or paste text | ⌥A |
| Translate a screenshot | ⌥S |
| Translate a paper | Open **Translate PDF** from the menu bar and drop in a PDF |

By default, the translation opens next to the selected text, even if you move the pointer before pressing Control.

Translating selections in other apps requires Accessibility access. Screenshots require Screen Recording access. You can translate typed text and PDFs without either permission. The app is ad hoc signed and has not been notarized by Apple.

## How it works

![Selections go directly to the translation model. For papers, Chiri analyzes the layout, extracts text or runs OCR, and produces bilingual Markdown.](docs/figures/chiri.png)

Chiri runs models on your Mac with llama.cpp and Metal. It loads the model on first use, keeps it ready for the next selection and unloads it after ten minutes of inactivity by default. In **Local AI**, you can adjust the timeout or switch to Index-Translate, LMT-60 or TranslateGemma.

Chiri uses PaddleOCR-VL for screenshots. For papers, it analyzes page layout and pairs each paragraph with its translation in a Markdown document that includes the original figures. Try **Fast** mode for PDFs with selectable text. It reads the text layer where possible. You can pause and resume a paper, and selections take priority while a translation is in progress. Check equations and tables against the original.

Chiri downloads models from Hugging Face. With a local model, your text stays on your Mac. If you enable an online translation service, it receives the text you translate with it.

## Source and license

Chiri builds on [Easydict](https://github.com/tisfeng/Easydict) by tisfeng and contributors. The source is distributed under the [GNU GPL v3](LICENSE). [Model weights](docs/user-docs/zh/LOCAL.md#模型和内存) are distributed separately under their respective licenses.

[Editable figure](docs/figures/chiri.svg) · [Contributing](CONTRIBUTING.md) · [Issues](https://github.com/KOP2020/Chiri/issues)
