import { useEffect, useRef, useState } from 'react'
import { StepScaffold } from './StepScaffold'
import { OrbitScanner } from './OrbitScanner'
import { t } from '../../lib/i18n'
import { runAppIndexing } from '../../lib/appMemories'
import { rankApps } from '../../lib/appSelection'
import { addAppNodes } from '../../lib/onboardingGraph'
import type { FileIndexStatus } from '../../../../shared/types'

type BuildProfileStepProps = {
  stepIndex: number
  totalSteps: number
  onContinue: () => void
  onBack?: () => void
  onSkip?: () => void
}

type Phase = 'scanning' | 'done'

/**
 * "Discovery" onboarding step. Unlike the old disk-access step there's no
 * button — the file index kicks off automatically on mount. The orbit animation
 * runs while scanning; when the scan resolves we swap the label, reveal the real
 * indexed-file count, and surface the Continue button. The count line always
 * reserves its height (non-breaking space placeholder) so nothing shifts when
 * the number arrives.
 */
export function BuildProfileStep({
  stepIndex,
  totalSteps,
  onContinue,
  onBack,
  onSkip
}: BuildProfileStepProps): React.JSX.Element {
  const [phase, setPhase] = useState<Phase>('scanning')
  const [fileCount, setFileCount] = useState<number | null>(null)
  // Guard against React StrictMode's double-invoke so we only kick one scan.
  const startedRef = useRef(false)

  useEffect(() => {
    if (startedRef.current) return
    startedRef.current = true
    void runScan().then((count) => {
      setFileCount(count)
      setPhase('done')
    })
  }, [])

  return (
    <StepScaffold
      stepIndex={stepIndex}
      totalSteps={totalSteps}
      align="left"
      eyebrow={t('DISCOVERY', '发现')}
      title={t('Start building your profile', '开始构建你的画像')}
      subtitle={t('Omi scans projects and recent files', '小蜗会扫描项目与最近文件')}
      onContinue={phase === 'done' ? onContinue : undefined}
      onBack={onBack}
      onSkip={onSkip}
    >
      <div className="flex w-full flex-col items-center gap-4 rounded-2xl border border-white/5 bg-white/[0.03] px-6 py-8">
        <OrbitScanner />
        <div className="flex flex-col items-center gap-1 text-center">
          <p className="text-sm font-medium text-white/85">
            {phase === 'scanning'
              ? t('Scanning your projects and apps', '正在扫描你的项目与应用')
              : t('Your workspace is mapped', '你的工作区已完成建图')}
          </p>
          {/* Placeholder keeps the line's height before the count is known. */}
          <p className="text-xs text-white/40">
            {fileCount == null
              ? ' '
              : t(
                  `${fileCount.toLocaleString()} files indexed`,
                  `已索引 ${fileCount.toLocaleString()} 个文件`
                )}
          </p>
        </div>
      </div>
    </StepScaffold>
  )
}

// Kick off the local file index and report how many files were indexed. Mirrors
// the old disk-access step's side effects: reveal the user's app nodes on the
// brain map and fire the "Uses <App>" memory + KG rebuild. The backend may ship
// on a separate branch; if absent we simulate a delay so onboarding still flows.
async function runScan(): Promise<number> {
  const api = window.omi as { indexFilesScan?: typeof window.omi.indexFilesScan }
  if (api.indexFilesScan) {
    try {
      const status = await ensureIndexed()
      try {
        const apps = await window.omi.indexFilesApps(200)
        await addAppNodes(rankApps(apps).map((a) => ({ name: a.name })))
      } catch {
        /* ignore — graph just won't gain app nodes */
      }
      void runAppIndexing().catch(() => {})
      return status.filesIndexed
    } catch {
      /* fall through to the simulated delay below */
    }
  }
  await new Promise((resolve) => setTimeout(resolve, 1500))
  return 0
}

// How long we're willing to wait on an index that a previous mount started.
const SCAN_POLL_MS = 500
const SCAN_WAIT_MAX_MS = 3 * 60_000

/**
 * The index is a full walk of the user's disk, and it lives in the MAIN process
 * — so it outlives this component. This step remounts on every renderer reload
 * (the main process reloads a crashed renderer) and on a relaunch that resumes
 * onboarding here, and blindly calling `indexFilesScan()` again is exactly the
 * "it scanned twice" the user sees. Reuse a finished index; wait out one that is
 * still running (a second call would return the *incomplete* count — the main
 * process drops re-entrant scans — and we'd report "0 files indexed").
 */
async function ensureIndexed(): Promise<FileIndexStatus> {
  const status = await window.omi.indexFilesStatus()
  if (status.running) return waitForRunningScan()
  if (status.filesIndexed > 0) return status
  return window.omi.indexFilesScan()
}

async function waitForRunningScan(): Promise<FileIndexStatus> {
  const deadline = Date.now() + SCAN_WAIT_MAX_MS
  let status = await window.omi.indexFilesStatus()
  while (status.running && Date.now() < deadline) {
    await new Promise((resolve) => setTimeout(resolve, SCAN_POLL_MS))
    status = await window.omi.indexFilesStatus()
  }
  return status
}
