// Pure presentation logic for the system-tray icon + context menu. Only TYPE
// imports from electron (erased at compile time), so it stays trivially
// unit-testable without an Electron runtime — same split as contextMenuTemplate.ts
// (pure) vs contextMenu.ts (wiring). tray.ts consumes describeTray() +
// buildTrayMenuTemplate() to drive the real Tray tooltip and context menu.
import type { MenuItemConstructorOptions } from 'electron'
import type { TrayListeningState } from '../shared/types'
import { brandName, isZhBrand } from '../shared/brand'

// The union lives in shared/types.ts (mirrored to the renderer); alias it here so
// the main process and renderer can never disagree on the set of tray states.
export type TrayState = TrayListeningState

export interface TrayPresentation {
  /** Tray tooltip (kept well under Windows' 127-char limit). */
  tooltip: string
  /** Label for the pause/resume context-menu item. */
  toggleLabel: string
}

export const TRAY_STATES: readonly TrayState[] = ['idle', 'listening', 'paused']

export function isTrayState(value: unknown): value is TrayState {
  return TRAY_STATES.includes(value as TrayState)
}

/**
 * Map a listening state to its tray presentation. Only the actively-listening
 * state offers "Pause listening"; idle (not yet listening) and paused both offer
 * "Resume listening". When an update is staged, the tooltip gets a "· update
 * ready" suffix so the tray hints at it without an extra icon.
 */
export function describeTray(
  state: TrayState,
  opts: { updateReady?: boolean } = {}
): TrayPresentation {
  // LOCAL ADAPT (XiaoWo): zh tray copy on this machine; test mode keeps the
  // English strings (brand word 小蜗) so trayState.test.ts stays in sync.
  const zh = isZhBrand()
  const name = brandName()
  const base: Record<TrayState, TrayPresentation> = zh
    ? {
        idle: { tooltip: name, toggleLabel: '继续收音' },
        listening: { tooltip: `${name} — 聆听中`, toggleLabel: '暂停收音' },
        paused: { tooltip: `${name} — 已暂停`, toggleLabel: '继续收音' }
      }
    : {
        idle: { tooltip: name, toggleLabel: 'Resume listening' },
        listening: { tooltip: `${name} — listening`, toggleLabel: 'Pause listening' },
        paused: { tooltip: `${name} — paused`, toggleLabel: 'Resume listening' }
      }
  const p = base[state]
  const readySuffix = zh ? ' · 有更新' : ' · update ready'
  return { ...p, tooltip: opts.updateReady ? `${p.tooltip}${readySuffix}` : p.tooltip }
}

// Electron-touching actions the tray menu triggers. Injected so the template
// builder stays pure/unit-testable; tray.ts binds the real implementations
// (window control, listening, updater, settings) via TrayDeps. Mirrors
// contextMenuTemplate.ts's ContextMenuDeps.
export interface TrayMenuActions {
  /** Surface + focus the main window (Open 小蜗). */
  showMainWindow: () => void
  /** Pause/Resume listening (the renderer flips its pref and reports back). */
  toggleListening: () => void
  /** Show the window and route to Settings. */
  openSettings: () => void
  /** Manually summon the top-edge companion bar — the only fallback on
   *  platforms where the global hotkey can't register (e.g. native Wayland;
   *  see desktop/windows/AGENTS.md's Linux dev environment section). Fires
   *  the same gesture as a hotkey tap (toggles open/closed). */
  openBar: () => void
  /** Run a manual update check (Mac's "Check for Updates…"). */
  checkForUpdates: () => void
  /** Flip the screen-analysis master. Labeled "Screen Analysis" on Windows: Mac's
   *  menu bar calls it "Screen Capture", but Windows already uses that label for the
   *  Rewind capture toggle (a different setting), so we disambiguate. */
  toggleScreenCapture: () => void
  /** Quit for real. */
  quit: () => void
}

/**
 * The tray context-menu template. Pure (returns plain descriptors) so it is
 * unit-tested without an Electron runtime; tray.ts feeds the result to
 * Menu.buildFromTemplate. Layout mirrors Mac's menu bar (OmiApp.swift): the
 * Screen Analysis toggle sits at the top and Check for Updates sits just before
 * Quit. `screenCaptureEnabled` drives the checkbox; `toggleLabel` is the
 * pause/resume label from describeTray. "Toggle 小蜗 Bar" has no Mac equivalent (the
 * bar is Windows/Linux-only) — it's the manual fallback for platforms where
 * the global summon hotkey can't register.
 */
export function buildTrayMenuTemplate(
  opts: { toggleLabel: string; screenCaptureEnabled: boolean },
  actions: TrayMenuActions
): MenuItemConstructorOptions[] {
  return [
    {
      type: 'checkbox',
      label: isZhBrand() ? '屏幕分析' : 'Screen Analysis',
      checked: opts.screenCaptureEnabled,
      click: () => actions.toggleScreenCapture()
    },
    { type: 'separator' },
    {
      label: isZhBrand() ? `打开${brandName()}` : 'Open 小蜗',
      click: () => actions.showMainWindow()
    },
    { label: isZhBrand() ? '唤出悬浮栏' : 'Toggle 小蜗 Bar', click: () => actions.openBar() },
    { label: opts.toggleLabel, click: () => actions.toggleListening() },
    { type: 'separator' },
    { label: isZhBrand() ? '设置' : 'Settings', click: () => actions.openSettings() },
    { type: 'separator' },
    {
      label: isZhBrand() ? '检查更新' : 'Check for Updates',
      click: () => actions.checkForUpdates()
    },
    { type: 'separator' },
    { label: isZhBrand() ? `退出${brandName()}` : 'Quit 小蜗', click: () => actions.quit() }
  ]
}
