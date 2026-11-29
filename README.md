<div align="center">

# **小蜗 (XiaoWo)**

本项目基于 [omi](https://github.com/BasedHardware/omi)(BasedHardware,MIT)二次开发。

### 实时聆听与转写,让每一句话都被听见

小蜗 captures your screen and conversations, transcribes in real-time, generates summaries and action items, and gives you an AI chat that remembers everything you've seen and heard. Works on desktop and phone.

[![GitHub Repo stars](https://img.shields.io/github/stars/BasedHardware/Omi?style=for-the-badge)](https://github.com/BasedHardware/Omi)&ensp;
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg?style=for-the-badge)](https://opensource.org/licenses/MIT)

[Developer Docs](https://docs.omi.me/) · [Help Center](https://help.omi.me)

</div>

## 小蜗是什么?

小蜗 is an open-source AI assistant platform: apps for phone and desktop that capture conversations and screen context, and a backend that turns what you say into memory you can search and chat with. The mobile apps, desktop apps, and backend are all open source in this repository (MIT); the hosted 小蜗云 service and paid plans (小蜗渠道待定).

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

In a development worktree, run `make setup` once. It installs the Git hooks and syncs the pinned backend Python environment that some pre-push checks use. Mobile and desktop environments stay opt-in.

```bash
make setup
```

<details>
<summary>Full Installation</summary>

For local development with the full backend stack:

1. Install prerequisites

```bash
xcode-select --install
uv --version
```

2. Clone and configure

```bash
git clone https://github.com/BasedHardware/omi.git
cd omi/desktop/macos
cp ../../backend/.env.template ../../backend/.env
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
│  │ (Swift/Python) │    │ (Flutter)         │            │
│  └───────┬────────┘    └─────────┬─────────┘            │
│          │   HTTPS/WS            │                      │
└──────────┼───────────────────────┼──────────────────────┘
           │                       │
           ▼                       ▼
┌─────────────────────────────────────────────────────────┐
│                  小蜗 Backend (Python)                  │
│                                                         │
│  ┌─────────┐  ┌──────────┐  ┌─────────┐  ┌──────────┐  │
│  │ Listen  │  │ Pusher   │  │ VAD     │  │ Diarizer │  │
│  │ (REST)  │  │ (WS)     │  │ (GPU)   │  │ (GPU)    │  │
│  └─────────┘  └──────────┘  └─────────┘  └──────────┘  │
│  ┌─────────┐  ┌──────────┐  ┌─────────┐  ┌──────────┐  │
│  │ STT     │  │ Firestore│  │ Redis   │  │ LLMs     │  │
│  │         │  │ (DB)     │  │ (Cache) │  │ (AI)     │  │
│  └─────────┘  └──────────┘  └─────────┘  └──────────┘  │
└─────────────────────────────────────────────────────────┘
```

| Component | Path | Stack |
|-----------|------|-------|
| **macOS app** | [`desktop/macos/`](desktop/macos/) | Swift, SwiftUI, Python desktop backend |
| Mobile app | [`app/`](app/) | Flutter (iOS & Android) |
| Backend API | [`backend/`](backend/) | Python, FastAPI, Firebase |
| SDKs | [`sdks/`](sdks/) | Device (Python/Swift/RN + multi-lang protocol) |
| AI Personas | [`web/personas-open-source/`](web/personas-open-source/) | Next.js |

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

## License

MIT. See [LICENSE](LICENSE).

<!-- SCA-2129 planted freeze test marker (2026-11-23): a docs-only product PR touching no backend service; it must land during a backend-integration-only incident freeze. -->
