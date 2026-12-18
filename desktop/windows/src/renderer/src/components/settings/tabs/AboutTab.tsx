// About settings tab. Mac reference: SettingsContentView+Controls.swift (About +
// Software Updates).
//
// Windows machinery used:
//  - window.omi.getAppVersion — Electron app name + version.
//  - External links via <a target="_blank"> (main routes http/https to the OS
//    browser through setWindowOpenHandler → shell.openExternal).
//  - Release notes via the existing whatsNewOpenNotes IPC (GitHub releases).
//  - Software updates: window.omi.checkForUpdates (electron-updater; inert in
//    unpackaged dev → "unsupported") and the staged-update restart affordance
//    (getPendingUpdate + onUpdateReady + quitApp), relocated here from General.
//
// Privacy Policy is intentionally not a link here: 小蜗's privacy content lives in
// the dedicated Privacy tab, and there is no confirmed standalone public URL to
// link without guessing.
import { useEffect, useState } from 'react'
import {
  Info,
  Globe,
  LifeBuoy,
  FileText,
  Newspaper,
  RefreshCw,
  Download,
  FlaskConical,
  ExternalLink,
  ChevronRight
} from 'lucide-react'
import type { UpdateCheckResult } from '../../../../../shared/types'
import { SettingRow } from '../SettingRow'
import { Toggle } from '../Toggle'
import { t } from '../../../lib/i18n'
import { LOCAL_FORK } from '../../../lib/localFork'
import { brandName } from '../../../../../shared/brand'

type Link = { label: string; icon: typeof Globe } & ({ href: string } | { onClick: () => void })

// LOCAL ADAPT: the 小蜗 build points at this project's own site, over https —
// the site serves a Let's Encrypt certificate that acme.sh renews
// (website/README.md, "现在的状态").
const LINKS: Link[] = [
  {
    label: t('Visit website', '访问官网'),
    icon: Globe,
    href: LOCAL_FORK ? 'https://xiaowozhushou.icu/' : 'https://omi.me'
  },
  {
    label: t('Help center', '帮助中心'),
    icon: LifeBuoy,
    href: LOCAL_FORK ? 'https://xiaowozhushou.icu/docs/' : 'https://help.omi.me'
  },
  {
    label: t('Terms of service', '服务条款'),
    icon: FileText,
    href: LOCAL_FORK ? 'https://xiaowozhushou.icu/terms/' : 'https://omi.me/terms'
  },
  {
    label: t('Release notes', '更新日志'),
    icon: Newspaper,
    onClick: () => window.omi?.whatsNewOpenNotes?.()
  }
]

function checkResultMessage(r: UpdateCheckResult): string {
  switch (r.status) {
    case 'unsupported':
      return t(
        `Updates install automatically. You're on version ${r.version ?? 'this build'}.`,
        `更新会自动安装。当前版本 ${r.version ?? '本构建'}。`
      )
    case 'up-to-date':
      return t(
        `You're on the latest version (${r.version ?? 'current'}).`,
        `已是最新版本（${r.version ?? '当前'}）。`
      )
    case 'update-available':
      return t(
        `Update available${r.version ? ` (version ${r.version})` : ''} — downloading in the background. 小蜗 will offer to restart once it's ready.`,
        `有可用更新${r.version ? `（版本 ${r.version}）` : ''} —— 正在后台下载。就绪后小蜗会提示重启。`
      )
    case 'error':
      return t(
        `Couldn't check for updates${r.message ? `: ${r.message}` : '.'}`,
        `检查更新失败${r.message ? `：${r.message}` : '。'}`
      )
    default:
      return ''
  }
}

export function AboutTab(): React.JSX.Element {
  const [version, setVersion] = useState<string | null>(null)
  const [name, setName] = useState<string | null>(null)
  const [pending, setPending] = useState<string | null>(null)
  const [checking, setChecking] = useState(false)
  const [checkMsg, setCheckMsg] = useState<string | null>(null)
  const [beta, setBeta] = useState<boolean | null>(null)

  useEffect(() => {
    void window.omi?.getAppVersion?.().then((v) => {
      if (!v) return
      setVersion(v.version)
      setName(v.name)
    })
    // The one-shot update:ready event usually fires while Settings is unmounted —
    // query the staged update on mount, and also subscribe for the live case.
    void window.omi?.getPendingUpdate?.().then((p) => {
      if (p?.version) setPending(p.version)
    })
    void window.omi?.getBetaUpdatesOptIn?.().then((v) => setBeta(!!v))
    return window.omi?.onUpdateReady?.((info) => setPending(info.version))
  }, [])

  const checkForUpdates = async (): Promise<void> => {
    setChecking(true)
    setCheckMsg(null)
    try {
      const res = await window.omi?.checkForUpdates?.()
      // Only report the result here. `update-available` means a newer version
      // exists in the feed, NOT that it is downloaded — promoting it to the
      // "Update ready / Restart to update" affordance made the button quit the
      // app with nothing staged, so it reopened on the same version (#10509).
      // The staged state comes from main alone (getPendingUpdate/onUpdateReady).
      if (res) setCheckMsg(checkResultMessage(res))
    } finally {
      setChecking(false)
    }
  }

  // Install the staged update and relaunch on the new version. Quitting alone
  // relies on install-on-quit, which never brings the app back up. If main says
  // nothing is staged, keep the app open and say so rather than quitting.
  const restartToUpdate = async (): Promise<void> => {
    const installing = await window.omi?.installUpdateNow?.().catch(() => false)
    if (installing) return
    setPending(null)
    setCheckMsg(
      t(
        'That update is no longer staged. 小蜗 will offer to restart once it downloads again.',
        '该更新已不在待安装状态。重新下载完成后小蜗会提示重启。'
      )
    )
  }

  // Opt in/out of pre-release (beta) builds. The pref is persisted in main and the
  // updater flips its channel + re-checks live; opting IN also kicks a UI check so
  // a newer beta shows up here immediately rather than on the next background poll.
  const toggleBeta = async (on: boolean): Promise<void> => {
    setBeta(on)
    const next = await window.omi?.setBetaUpdatesOptIn?.(on)
    if (typeof next === 'boolean') setBeta(next)
    if (on) void checkForUpdates()
  }

  return (
    <>
      <SettingRow
        icon={Info}
        title={t('小蜗 for Windows', `${brandName()} Windows 版`)}
        subtitle={
          version
            ? t(
                `Version ${version}${name && name.toLowerCase() !== 'omi' ? ` · ${name}` : ''}`,
                `版本 ${version}${name && name.toLowerCase() !== 'omi' ? ` · ${name}` : ''}`
              )
            : t('Loading version…', '加载版本信息…')
        }
        keywords="about version build app info 小蜗"
      />

      <SettingRow
        icon={Globe}
        title={t('Links', '链接')}
        subtitle={t(
          'Learn more about 小蜗, get help, and read the terms.',
          '了解更多、获取帮助、阅读条款。'
        )}
        keywords="website help support terms release notes links docs"
      >
        <div className="divide-y divide-white/[0.06] overflow-hidden rounded-xl border border-white/10 bg-white/[0.02]">
          {LINKS.map((l) => {
            const Icon = l.icon
            const isExternal = 'href' in l
            const className =
              'flex w-full items-center gap-3 px-4 py-3 text-sm text-white/85 transition-colors hover:bg-white/[0.05]'
            const inner = (
              <>
                <Icon className="h-4 w-4 shrink-0 text-white/55" strokeWidth={1.75} />
                <span className="flex-1 text-left">{l.label}</span>
                {isExternal ? (
                  <ExternalLink className="h-4 w-4 shrink-0 text-white/35" strokeWidth={1.75} />
                ) : (
                  <ChevronRight className="h-4 w-4 shrink-0 text-white/35" strokeWidth={1.75} />
                )}
              </>
            )
            return isExternal ? (
              <a key={l.label} href={l.href} target="_blank" rel="noreferrer" className={className}>
                {inner}
              </a>
            ) : (
              <button key={l.label} type="button" onClick={l.onClick} className={className}>
                {inner}
              </button>
            )
          })}
        </div>
      </SettingRow>

      <SettingRow
        icon={RefreshCw}
        title={t('Software updates', '软件更新')}
        subtitle={t(
          '小蜗 updates itself in the background and installs the next time you restart.',
          '小蜗在后台自动更新，下次重启时安装。'
        )}
        keywords="update upgrade version check for updates release"
        note={checkMsg && <p className="text-xs text-white/60">{checkMsg}</p>}
        control={
          <button
            type="button"
            onClick={() => void checkForUpdates()}
            disabled={checking}
            className="rounded-md border border-white/15 px-3 py-1.5 text-xs text-white transition-colors hover:bg-white/10 disabled:opacity-40"
          >
            {checking ? t('Checking…', '检查中…') : t('Check for updates', '检查更新')}
          </button>
        }
      />

      <SettingRow
        icon={FlaskConical}
        dot={beta ? 'on' : 'off'}
        title={t('Receive beta updates', '接收测试版更新')}
        subtitle={t(
          'Get pre-release versions early. Beta builds get new features first but may be less stable. Turn off to stay on stable releases.',
          '提前获取预发布版本。测试版先用上新功能但可能不够稳定。关闭则留在稳定版。'
        )}
        keywords="beta prerelease pre-release channel early access insider unstable updates test"
        control={
          <Toggle
            on={!!beta}
            onChange={(on) => void toggleBeta(on)}
            disabled={beta === null}
            label={t('Receive beta updates', '接收测试版更新')}
          />
        }
      />

      {pending && (
        <SettingRow
          icon={Download}
          dot="on"
          title={t('Update ready', '更新就绪')}
          subtitle={t(
            `Version ${pending} is ready. Restart 小蜗 to apply it.`,
            `版本 ${pending} 已就绪。重启小蜗以应用。`
          )}
          keywords="update upgrade restart version release ready"
          control={
            <button
              type="button"
              onClick={() => void restartToUpdate()}
              className="rounded-md bg-white px-3 py-1.5 text-xs font-medium text-black transition-opacity hover:opacity-90"
            >
              {t('Restart to update', '重启以更新')}
            </button>
          }
        />
      )}
    </>
  )
}
