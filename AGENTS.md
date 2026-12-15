# 小蜗 agent guide

Read the guide for the area you are changing. `CLAUDE.md` points here.

## Routes

| Working on | Read |
|---|---|
| Flutter app | `app/AGENTS.md` |
| macOS desktop | `desktop/macos/AGENTS.md` |
| Windows/Linux desktop | `desktop/windows/AGENTS.md` |
| On-device backend surfaces | `tools/flutter_backend/README.md`, `app/lib/local_backend/` |
| CI / deployment workflows | `.github/AGENTS.md` |
| Product behavior / UI | `PRODUCT.md`, `product/invariants/`; macOS UI: `desktop/macos/docs/ux-contract.md` |
| Shared client behavior | `contracts/parity/README.md` |
| Released-client compatibility | `contracts/client-compat/` |
| Fallbacks / fail-open paths | `.github/agent-docs/fallback-telemetry.md` |
| App E2E | `app/e2e/SKILL.md`, `desktop/macos/e2e/SKILL.md` |
| Failure-class classification | `product/failure-classes.md`, `scripts/failure-class` |
| Formatting | `.github/agent-docs/formatting.md` |
| Agent documentation / new checks | `.github/agent-docs/doc-maintenance.md` |
| 项目管理 / 阶段跟踪 | Linear（HX 团队，项目「小蜗第一阶段测试刷新」）；GitHub issue 仅作镜像。阶段材料在 hx-ARB33P 的 `~/xw-test-refresh/`，不进本仓库；`docs/test-plans/` 已不再跟踪 |

## Repository conventions

- Use a task worktree based on current `origin/xiaowo-main`. `make setup` installs the repository hooks, including staged-file formatting. Keep Git identity in the user's configuration; temporary test identities use `git -c`.
- Upstream `xiaowo-main` changes land through PRs with merge commits, never squash or direct pushes.
- macOS development uses dev or `omi-*` named bundles. Do not stop or replace the production 小蜗正式版 or 小蜗内测版 apps; bundle details and commands live in the macOS guide.
- This fork ships no server: the app talks to the configured remote service, or to the in-process Dart backend under `tools/flutter_backend` when built with `--dart-define=OMI_EMBEDDED_BACKEND=true`. Do not reintroduce a separately deployed backend.
- Migrate in-tree callers together rather than preserving retired APIs with compatibility wrappers. Released clients follow the compatibility contracts above.
- Run the component's documented verification and `make preflight`. For PR metadata, start with `scripts/pr-preflight --suggest`, then validate the draft with `scripts/pr-preflight --pr-body-file <file>`. These tools identify required invariant citations and failure-class declarations.

Keep this file a router. Add repository-specific facts at their owning guide; omit generic agent behavior and duplicated procedures. Size budgets live in `.github/scripts/check_agents_md_lean.py`.
