import { describe, expect, mock, test } from 'claude-code/testing'
import type { Engine } from 'claude-code/testing'
import type { On, TurnStepInput } from 'claude-code'

const BIG = 'claude-opus-5-5'
const SMALL_ID = 'claude-haiku-5-5'

type World = {
  steps: TurnStepInput[]
  statuses: (string | undefined)[]
  classified: string[]
}

// Stands for the engine beneath the mod: the classifier answers `label`, each
// step answers on the model it was sent to, Haiku asking for `smallTool` once.
function world(on: On, label: string, smallTool?: string, stored: Record<string, unknown> = {}): World {
  const w: World = { steps: [], statuses: [], classified: [] }
  mock.clock(on)
  mock.store(on, stored)
  on('model.complete', (_, e) => {
    w.classified.push(e.prompt)
    return {
      value: {
        isAnswered: true,
        text: label,
        usage: { input_tokens: 50, output_tokens: 1, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 },
      },
    }
  })
  on('ui.status', (_, e) => {
    w.statuses.push(e.text)
    return { value: undefined }
  })
  on('turn.start', (_, e) => ({ turnId: e.turnId }))
  on('turn.complete', (_, e) => ({ text: e.answer }))
  on('tool.call', () => ({ result: {} }))
  on('turn.step', async function* (_, e) {
    w.steps.push(e)
    const isSmall = e.model === 'haiku'
    const wantsTool = isSmall && smallTool !== undefined && e.index === 0
    return {
      turnId: e.turnId,
      index: e.index,
      answer: wantsTool ? '' : 'fertig',
      toolUses: wantsTool ? [{ name: smallTool, input: {} }] : [],
      stopReason: wantsTool ? 'tool_use' : 'end_turn',
      usage: {
        input_tokens: 10,
        output_tokens: 20,
        cache_read_input_tokens: 1000,
        cache_creation_input_tokens: 0,
        model: isSmall ? SMALL_ID : BIG,
      },
    }
  })
  return w
}

async function step($: Engine, turnId: string, index: number) {
  const stream = $.turn.step({ turnId, index, model: BIG, effort: 'medium', messageCount: 3 })
  for await (const _ of stream) {
    // read to the end
  }
  return stream.result
}

describe('register', () => {
  test('a simple question goes to Haiku, and the status line names it', async ($, on) => {
    const w = world(on, 'KLEIN')

    await $.turn.start({ text: 'Was ist ein Git-Rebase?', turnId: 't1' })
    await step($, 't1', 0)
    await $.turn.complete({ turnId: 't1', answer: 'fertig', durationMs: 5, isAborted: false, reason: 'answer' })

    expect(w.steps[0]?.model).toBe('haiku')
    expect(w.steps[0]?.effort).toBe('low')
    expect(w.statuses.at(-1)).toBe('● Antwort von Haiku 5.5 (Kleinkram) · Sitzung: 1× klein · 0× groß')
  })

  test('real work stays on the session model', async ($, on) => {
    const w = world(on, 'GROSS')

    await $.turn.start({ text: 'Refaktoriere das Login-Modul und schreib Tests dazu.', turnId: 't2' })
    await step($, 't2', 0)
    await $.turn.complete({ turnId: 't2', answer: 'fertig', durationMs: 5, isAborted: false, reason: 'answer' })

    expect(w.steps[0]?.model).toBe(BIG)
    expect(w.statuses.at(-1)).toBe('● Antwort von Opus 5.5 (richtige Arbeit) · Sitzung: 0× klein · 1× groß')
  })

  test('Haiku reaching for Edit hands the turn to the big model', async ($, on) => {
    const w = world(on, 'KLEIN', 'Edit')

    await $.turn.start({ text: 'Mach mal schnell den Tippfehler weg', turnId: 't3' })
    await step($, 't3', 0)
    const edit = await $.tool.call({ tool: 'Edit', file_path: '/a.ts', old_string: 'teh', new_string: 'the' })
    await step($, 't3', 1)
    await $.turn.complete({ turnId: 't3', answer: 'fertig', durationMs: 5, isAborted: false, reason: 'answer' })

    expect(JSON.stringify(edit)).toContain('Kontingent-Schoner')
    expect(w.steps.map(s => s.model)).toEqual(['haiku', BIG])
    expect(w.statuses.at(-1)).toBe(
      '● Antwort von Haiku 5.5 → Opus 5.5 (hochgestuft: Edit nötig) · Sitzung: 0× klein · 1× groß',
    )
  })

  test('long prompts skip the classifier; subagents are left alone', async ($, on) => {
    const w = world(on, 'KLEIN')

    await $.turn.start({ text: 'x'.repeat(2000), turnId: 't4' })
    await step($, 't4', 0)
    const sub = $.turn.step({ turnId: 't5', index: 0, model: BIG, messageCount: 1, agentId: 'a1' })
    for await (const _ of sub) {
      // read to the end
    }

    expect(w.classified).toEqual([])
    expect(w.steps.map(s => s.model)).toEqual([BIG, BIG])
  })

  test('/kontingent gross pins the big model', async ($, on) => {
    const w = world(on, 'KLEIN')
    on('command.register', () => ({ value: { command: 'kontingent' } }))
    on('session.start', (_, e) => ({ cwd: e.cwd }))
    await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })

    const answer = await $.command.run({
      command: 'kontingent',
      args: 'groß',
      origin: { kind: 'composer' },
      presentation: { isFullscreen: false, columns: 80 },
    })
    await $.turn.start({ text: 'Wie spät ist es?', turnId: 't6' })
    await step($, 't6', 0)

    expect(JSON.stringify(answer)).toContain('Modus: gross')
    expect(w.classified).toEqual([])
    expect(w.steps[0]?.model).toBe(BIG)
  })

  test('a mode chosen in an earlier session is kept', async ($, on) => {
    const w = world(on, 'GROSS', undefined, { mode: 'klein' })
    on('command.register', () => ({ value: { command: 'kontingent' } }))
    on('session.start', (_, e) => ({ cwd: e.cwd }))
    await $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })

    await $.turn.start({ text: 'Bau mir ein neues Feature', turnId: 't7' })
    await step($, 't7', 0)

    expect(w.classified).toEqual([])
    expect(w.steps[0]?.model).toBe('haiku')
  })
})
