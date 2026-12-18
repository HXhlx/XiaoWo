<div align="center">

# **小蜗助手 (XiaoWo)**

本项目基于 [omi](https://github.com/BasedHardware/omi)(BasedHardware,MIT)二次开发。

### 实时聆听与转写,让每一句话都被听见

小蜗 captures your screen and conversations, transcribes in real-time, generates summaries and action items, and gives you an AI chat that remembers everything you've seen and heard. Works on desktop and phone.

[![GitHub Repo stars](https://img.shields.io/github/stars/BasedHardware/Omi?style=for-the-badge)](https://github.com/BasedHardware/Omi)&ensp;
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg?style=for-the-badge)](https://opensource.org/licenses/MIT)

[Developer Docs](https://docs.omi.me/) · [Help Center](https://help.omi.me)

</div>

## 小蜗是什么?

小蜗 is a local-first, open-source AI assistant platform: apps for phone and desktop that capture conversations and screen context, and a backend that turns what you say into memory you can search and chat with. The mobile apps, desktop apps, and backend are all open source in this repository under the MIT license, free to use, change, and share. There is no hosted 小蜗 service and no paid plan: the backend can run inside the app on your own device, and anyone can build and share their own. 小蜗 is a second development of [omi](https://github.com/BasedHardware/omi) (BasedHardware), which is also MIT-licensed.

## Quick Start

### macOS

```sh
git clone https://github.com/BasedHardware/omi.git && cd omi/desktop/macos && ./run.sh --yolo
```

Builds the macOS app, connects to the cloud backend, and launches. No env files, no credentials, no local backend.

> **Requirements:** macOS 14+, [Xcode](https://developer.apple.com/xcode/) (includes Swift & code signing), [Node.js](https://nodejs.org/)

### Windows

```powershell
git clone https://github.com/BasedHardware/omi.git
cd omi\desktop\windows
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
git clone https://github.com/BasedHardware/omi.git
cd omi/desktop/macos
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
│        小蜗 Backend (hosted service, or in-process)      │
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

Everything for builders lives at **[docs.omi.me](https://docs.omi.me)**: apps and webhooks, the Developer API, the MCP server, the CLI, SDKs, and how 小蜗 works. End-user guides live in the [help center](https://help.omi.me).

- [小蜗是什么](https://docs.omi.me/doc/get_started/what-is-omi) · [Choose your path](https://docs.omi.me/doc/get_started/choose-your-path)
- [Developer API](https://docs.omi.me/doc/developer/api/overview) · [API reference](https://docs.omi.me/api-reference/introduction)
- [Build apps](https://docs.omi.me/doc/developer/apps/Introduction) · [MCP server](https://docs.omi.me/doc/developer/mcp/introduction) · [CLI](https://docs.omi.me/doc/developer/cli/introduction) · [SDKs](https://docs.omi.me/doc/developer/sdk/sdk)
- [Developer changelog](https://docs.omi.me/doc/reference/changelog)

## Contributing

Contributions are welcome: bug reports with reproductions, apps and integrations built on the platform, community ports, and core PRs. Read the [contribution guide](https://docs.omi.me/doc/developer/Contribution) and [`CONTRIBUTING.md`](CONTRIBUTING.md) first; [`PRODUCT.md`](PRODUCT.md) describes the product direction and invariants. Paid, team-posted [bounties](https://docs.omi.me/doc/contribute/bounties) appear on issues labeled "Paid Bounty 💰".

Community: [Code of Conduct](CODE_OF_CONDUCT.md). User support: [help.omi.me](https://help.omi.me). Business and legal: (小蜗渠道待定).

## 联系我们

| 方式 | 号码 |
|---|---|
| QQ 群（答疑群） | 1139394677 |
| QQ | 1367557521 |
| 微信 | hxhlx743 |
| 邮箱 | [1367557521@qq.com](mailto:1367557521@qq.com) |
| 视频 | [抖音](https://www.iesdouyin.com/share/user/334711722090071?sec_uid=MS4wLjABAAAA17thD57ZeUVuIlvCfCOZRQjz2zeFmeFqq4pr8la6zVM)、[快手](https://www.kuaishou.com/profile/3xtnice66x3pxsg)、[B 站](https://space.bilibili.com/24053411) |

## License

MIT. See [LICENSE](LICENSE).

<!-- SCA-2129 planted freeze test marker (2026-11-23): a docs-only product PR touching no backend service; it must land during a backend-integration-only incident freeze. -->
