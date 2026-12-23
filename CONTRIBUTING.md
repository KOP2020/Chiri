# Contributing to Chiri

For a bug report, include your macOS version, Mac chip and memory, Chiri version, model and quantization. Describe the shortest steps that reproduce the problem. For a translation issue, give a short, non-sensitive example and explain which meaning changed. For PDFs, note the page number and whether fast mode was enabled.

Please omit credentials, personal documents, absolute file paths and translation history. A small example that you can share publicly is usually enough.

## Development

1. Follow the [build guide](docs/local-build.md) to prepare the native workers and Xcode environment.
2. Create a branch from `main`. Keep the change focused and add a regression test for a reproducible bug.
3. Run the relevant tests and `.agents/scripts/agent-preflight.py`. Describe the test environment and any checks you could not run.
4. Open a pull request against [KOP2020/Chiri](https://github.com/KOP2020/Chiri). Include screenshots for changes to the interface.

The Xcode project and scheme retain the name Easydict. The desktop client derives from [Easydict](https://github.com/tisfeng/Easydict) and is distributed under the [GNU GPL v3](LICENSE).
