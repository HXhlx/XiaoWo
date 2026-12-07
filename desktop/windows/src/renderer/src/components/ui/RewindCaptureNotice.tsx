import { useEffect, useState } from 'react'
import { MonitorX, X } from 'lucide-react'
import { t } from '../../lib/i18n'
import { brandName } from '../../../../shared/brand'
import type { RewindCaptureDiagnostics } from '../../../../shared/types'

// Shown once, at the top of the main window, when Rewind is enabled but can't
// actually get a screen source. Before this, the failure (desktopCapturer's
// getSources() throwing) surfaced only as a console.error the user never
// sees — Rewind would just never start capturing, silently. Same "make the
// failure honest" spirit as DbRecoveryNotice.
//
// Neutral/white styling only — no purple (INV-UI-1), no alarm-red for what is
// an environment/config gap, not data loss.

export function RewindCaptureNotice(): React.JSX.Element | null {
  const [captureEnabled, setCaptureEnabled] = useState(false)
  const [diagnostics, setDiagnostics] = useState<RewindCaptureDiagnostics | null>(null)
  const [dismissed, setDismissed] = useState(false)

  useEffect(() => {
    let alive = true
    void window.omi
      .rewindGetSettings()
      .then((s) => {
        if (alive) setCaptureEnabled(s.captureEnabled)
      })
      .catch(() => {
        // A missing/failing settings channel must never break the app shell.
      })
    void window.omi
      .rewindCaptureDiagnostics()
      .then((d) => {
        if (alive) setDiagnostics(d)
      })
      .catch(() => {
        // A missing/failing diagnostics channel must never break the app shell.
      })
    return () => {
      alive = false
    }
  }, [])

  // Only relevant when the user actually wants Rewind on — showing this to
  // someone who has it off would just be irrelevant noise.
  if (dismissed || !captureEnabled || !diagnostics || diagnostics.available) return null

  const body = diagnostics.likelyMissingLinuxPortal
    ? t(
        "Your Linux desktop doesn't have a working screen-sharing portal for this compositor, so 小蜗 can't get a screen source. Install a matching xdg-desktop-portal backend (e.g. xdg-desktop-portal-wlr for niri/Sway/Hyprland), make sure it's preferred for ScreenCast, then restart 小蜗.",
        `当前 Linux 桌面缺少可用的屏幕共享 portal，${brandName()}无法获取屏幕画面。请安装匹配的 xdg-desktop-portal 后端（如 niri/Sway/Hyprland 使用 xdg-desktop-portal-wlr），并将其设为 ScreenCast 首选，然后重启${brandName()}。`
      )
    : t(
        `小蜗 couldn't get a screen source${diagnostics.reason ? ` (${diagnostics.reason})` : ''}. Recording will stay off until this is resolved.`,
        `${brandName()}无法获取屏幕画面${diagnostics.reason ? `（${diagnostics.reason}）` : ''}。问题解决前将保持停止录制。`
      )

  return (
    <div
      role="status"
      className="glass mx-4 mt-3 flex items-start gap-3 border border-white/15 px-4 py-3"
    >
      <MonitorX className="mt-0.5 h-4 w-4 shrink-0 text-white/85" />
      <div className="min-w-0 flex-1">
        <div className="text-sm font-medium text-white/95">
          {t("Screen recording isn't working", '屏幕录制无法工作')}
        </div>
        <div className="mt-0.5 break-words text-xs leading-relaxed text-white/65">{body}</div>
      </div>
      <button
        onClick={() => setDismissed(true)}
        className="-mr-1 -mt-1 rounded-md p-1 text-white/45 hover:bg-white/10 hover:text-white"
        aria-label={t('Dismiss', '关闭')}
      >
        <X className="h-3.5 w-3.5" />
      </button>
    </div>
  )
}
