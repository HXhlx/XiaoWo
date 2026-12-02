import { useState } from 'react'
import { Sparkles } from 'lucide-react'
import { StepScaffold } from './StepScaffold'
import { t } from '../../lib/i18n'
import { generateGoal } from '../../lib/goals'

type GoalStepProps = {
  stepIndex: number
  totalSteps: number
  aside?: React.ReactNode
  /** App names already in the onboarding brain map — used to personalize the
   *  AI-generated goal. */
  apps: string[]
  /** Commit the chosen goal text and advance. */
  onContinue: (goal: string) => void
  onBack?: () => void
  onSkip?: () => void
}

// The two starter goals offered on the desktop app. They have no number, so the
// backend sync falls back to a target_value of 1 (see parseTargetValue).
const SUGGESTED = [
  'Be more productive and focused every day',
  'Make meaningful progress on my projects'
]

// Render-only zh labels. The SUGGESTED strings stay English because the chosen
// text is what gets committed (setPreferences/createGoal) and what `picked ===`
// compares and the cards use as their React key.
const GOAL_ZH: Record<string, string> = {
  'Be more productive and focused every day': '每天更高效、更专注',
  'Make meaningful progress on my projects': '在项目上取得实质性进展'
}

// A goal card: rounded panel matching the permission-step cards. `selected`
// flips it to the solid-white highlight just before advancing.
function GoalCard({
  label,
  selected,
  onClick,
  className = ''
}: {
  label: string
  selected: boolean
  onClick: () => void
  className?: string
}): React.JSX.Element {
  return (
    <button
      type="button"
      onClick={onClick}
      className={
        'rounded-xl px-5 py-4 text-left text-sm font-medium transition-colors ' +
        (selected ? 'bg-white text-black' : 'bg-white/[0.06] text-white/80 hover:bg-white/[0.1]') +
        ' ' +
        className
      }
    >
      {label}
    </button>
  )
}

export function GoalStep({
  stepIndex,
  totalSteps,
  aside,
  apps,
  onContinue,
  onBack,
  onSkip
}: GoalStepProps): React.JSX.Element {
  // 'choose'   — the four buttons.
  // 'typing'   — the editable textarea (Type my own / review an AI draft).
  // The AI button toggles `generating` while it waits on the LLM.
  const [mode, setMode] = useState<'choose' | 'typing'>('choose')
  const [draft, setDraft] = useState('')
  const [generating, setGenerating] = useState(false)
  // Which suggested card is briefly highlighted before we advance.
  const [picked, setPicked] = useState<string | null>(null)

  const commit = (goal: string): void => {
    const text = goal.trim()
    if (!text) return
    onContinue(text)
  }

  const pickSuggested = (goal: string): void => {
    if (picked) return
    setPicked(goal)
    // Brief highlight before advancing, mirroring the "How did you hear" step.
    setTimeout(() => commit(goal), 250)
  }

  const runGenerate = async (): Promise<void> => {
    if (generating) return
    setGenerating(true)
    try {
      const goal = await generateGoal(apps)
      // Drop the suggestion into the editable textarea so the user can review
      // and tweak it before committing, rather than auto-advancing on it.
      setDraft(goal)
      setMode('typing')
    } catch {
      // If generation fails, just open an empty box so the user can type.
      setMode('typing')
    } finally {
      setGenerating(false)
    }
  }

  return (
    <StepScaffold
      stepIndex={stepIndex}
      totalSteps={totalSteps}
      eyebrow={t('GOAL', '目标')}
      title={t('Pick one goal.', '选一个目标。')}
      subtitle={t(
        'Selecting a correct and detailed goal is very important - Omi will optimize all advice to achieve that goal. Make sure your goal contains a number to measure progress.',
        '选择一个准确且具体的目标非常重要 ——小蜗会围绕该目标优化所有建议。请确保目标中包含一个可用于衡量进度的数字。'
      )}
      align="left"
      aside={aside}
      onBack={onBack}
      onSkip={onSkip}
    >
      {mode === 'choose' ? (
        <div className="flex w-full flex-col gap-2.5">
          <div className="grid grid-cols-2 gap-2.5">
            {SUGGESTED.map((goal) => (
              <GoalCard
                key={goal}
                label={t(goal, GOAL_ZH[goal] ?? goal)}
                selected={picked === goal}
                onClick={() => pickSuggested(goal)}
              />
            ))}
          </div>
          <GoalCard
            label={t('Type my own', '自己输入')}
            selected={false}
            onClick={() => {
              setDraft('')
              setMode('typing')
            }}
            className="text-center"
          />
          <button
            type="button"
            onClick={() => void runGenerate()}
            disabled={generating}
            className={
              'flex items-center justify-center gap-2 rounded-xl px-5 py-4 text-center text-sm font-medium transition-colors ' +
              (generating
                ? 'cursor-wait bg-white/[0.06] text-white/50'
                : 'bg-white/[0.06] text-white/80 hover:bg-white/[0.1]')
            }
          >
            <Sparkles className="h-4 w-4" />
            {generating ? t('Generating…', '生成中…') : t('Let AI generate it', '让 AI 生成')}
          </button>
        </div>
      ) : (
        <div className="flex w-full flex-col gap-3">
          <textarea
            autoFocus
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            rows={3}
            placeholder={t(
              'e.g. Ship 2 product features every week',
              '例如：每周交付 2 个产品功能'
            )}
            className="w-full resize-none rounded-xl bg-white/[0.06] px-5 py-4 text-sm text-white/90 placeholder:text-white/30 focus:bg-white/[0.1] focus:outline-none"
          />
          <div className="flex items-center gap-3">
            <button
              type="button"
              onClick={() => setMode('choose')}
              className="rounded-xl bg-white/[0.06] px-5 py-3 text-sm font-medium text-white/70 transition-colors hover:bg-white/[0.1]"
            >
              {t('Back', '返回')}
            </button>
            <button
              type="button"
              onClick={() => commit(draft)}
              disabled={!draft.trim()}
              className="rounded-xl bg-white px-8 py-3 text-sm font-medium text-black transition-opacity hover:opacity-90 disabled:cursor-not-allowed disabled:opacity-50"
            >
              {t('Continue', '继续')}
            </button>
          </div>
        </div>
      )}
    </StepScaffold>
  )
}
