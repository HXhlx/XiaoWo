<div align="center">

# **小蜗助手 (XiaoWo)**

本项目基于 [omi](https://github.com/BasedHardware/omi)(BasedHardware,MIT)二次开发。

### 实时聆听与转写,让每一句话都被听见

小蜗 captures your screen and conversations, transcribes in real-time, generates summaries and action items, and gives you an AI chat that remembers everything you've seen and heard. Works on desktop and phone.

[![GitHub Repo stars](https://img.shields.io/github/stars/HXhlx/XiaoWo?style=for-the-badge)](https://github.com/HXhlx/XiaoWo)&ensp;
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg?style=for-the-badge)](https://opensource.org/licenses/MIT)

[使用说明](https://xiaowozhushou.icu/docs/) · [找人帮忙](https://xiaowozhushou.icu/docs/help/)

</div>

## 小蜗是什么?

小蜗 is a local-first, open-source AI assistant platform: apps for phone and desktop that capture conversations and screen context, and a backend that turns what you say into memory you can search and chat with. The mobile apps, desktop apps, and backend are all open source in this repository under the MIT license, free to use, change, and share. This fork does not deploy a backend of its own: the apps connect to a configured remote service, or run the Dart backend in-process on your own device. There is no paid plan, and anyone can build and share their own. 小蜗 is a second development of [omi](https://github.com/BasedHardware/omi) (BasedHardware), which is also MIT-licensed.

## Quick Start

### macOS

```sh
git clone https://github.com/HXhlx/XiaoWo.git && cd XiaoWo/desktop/macos && ./run.sh --yolo
```

Builds the macOS app, connects to the configured remote service, and launches. No env files, no credentials, no local backend.

> **Requirements:** macOS 14+, [Xcode](https://developer.apple.com/xcode/) (includes Swift & code signing), [Node.js](https://nodejs.org/)

### Windows

```powershell
git clone https://github.com/HXhlx/XiaoWo.git
cd XiaoWo\desktop\windows
npm install
copy .env.example .env
npm run dev
```

Starts the Windows desktop app from source using the public config in `.env.example`.

> **Requirements:** [Node.js](https://nodejs.org/)

In a development worktree, run `make setup` once. It installs the Git hooks. Mobile and desktop environments stay opt-in.

```bash
make setup
```

<details>
<summary>Full Installation</summary>

The macOS app connects to the configured remote service; there is no local
backend to configure.

1. Install prerequisites

```bash
xcode-select --install
```

2. Clone and configure

```bash
git clone https://github.com/HXhlx/XiaoWo.git
cd XiaoWo/desktop/macos
cp .env.example .env   # set the service address you want to target
```

3. Build and run

```bash
./run.sh
```

See [desktop/macos/README.md](desktop/macos/README.md) for environment variables and credential setup.

### Mobile App

```bash
cd app && bash setup.sh ios    # or: bash setup.sh android
```

</details>

<details>
<summary>How it works</summary>


```
┌─────────────────────────────────────────────────────────┐
│                      Your Devices                       │
│                                                         │
│  ┌────────────────┐    ┌───────────────────┐            │
│  │ macOS App      │    │ Mobile App        │            │
│  │ (Swift)        │    │ (Flutter)         │            │
│  └───────┬────────┘    └─────────┬─────────┘            │
│          │   HTTPS/WS            │                      │
└──────────┼───────────────────────┼──────────────────────┘
           │                       │
           ▼                       ▼
┌─────────────────────────────────────────────────────────┐
│        小蜗 Backend (remote service, or in-process)      │
│                                                         │
│  The mobile app can host the Dart backend in its own    │
│  process (--dart-define=OMI_EMBEDDED_BACKEND=true) with  │
│  on-device STT / TTS / embedding surfaces instead of a  │
│  second server.                                         │
└─────────────────────────────────────────────────────────┘
```

| Component | Path | Stack |
|-----------|------|-------|
| **macOS app** | [`desktop/macos/`](desktop/macos/) | Swift, SwiftUI |
| Windows desktop app | [`desktop/windows/`](desktop/windows/) | Electron, TypeScript |
| Mobile app | [`app/`](app/) | Flutter (iOS & Android) |
| On-device backend | [`tools/flutter_backend/`](tools/flutter_backend/) | Dart (in-process, optional) |

</details>

## Documentation

Project documentation lives in this repository; end-user guides live on the [小蜗助手 website](https://xiaowozhushou.icu/).

- Product direction: [`PRODUCT.md`](PRODUCT.md) · [`product/invariants/`](product/invariants/) · [requirements](docs/requirements/xiaowo-mobile-requirements.md)
- Repo guide: [`AGENTS.md`](AGENTS.md) · [`CONTRIBUTING.md`](CONTRIBUTING.md) · [app README](app/README.md) · [in-process backend](tools/flutter_backend/README.md)
- Website pages: [使用说明](https://xiaowozhushou.icu/docs/) · [常见问题](https://xiaowozhushou.icu/docs/faq/) · [找人帮忙](https://xiaowozhushou.icu/docs/help/) · [开发者](https://xiaowozhushou.icu/developers/) · [更新日志](https://xiaowozhushou.icu/changelog/)
- Legal: [隐私政策](https://xiaowozhushou.icu/privacy/) · [用户协议](https://xiaowozhushou.icu/terms/)

## Contributing

Contributions are welcome: bug reports with reproductions, community ports, and core PRs. Read [`CONTRIBUTING.md`](CONTRIBUTING.md) first; [`PRODUCT.md`](PRODUCT.md) describes the product direction and invariants.

Community: [Code of Conduct](CODE_OF_CONDUCT.md). User support: [找人帮忙](https://xiaowozhushou.icu/docs/help/). Business and legal: [隐私政策](https://xiaowozhushou.icu/privacy/) · [用户协议](https://xiaowozhushou.icu/terms/).

## 联系我们

公开联系方式见官网「找人帮忙」页：<https://xiaowozhushou.icu/docs/help/>；视频账号链接见官网主页「视频」段。隐私政策与用户协议见 <https://xiaowozhushou.icu/privacy/> 与 <https://xiaowozhushou.icu/terms/>。

## License

MIT. See [LICENSE](LICENSE).

<!-- SCA-2129 planted freeze test marker (2026-11-23): a docs-only product PR touching no backend service; it must land during a backend-integration-only incident freeze. -->
