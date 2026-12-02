import type { EngineInterface, Register } from 'claude-code'

// Kontingent-Schoner: jede Anfrage im Hauptgespräch wird vor der ersten
// Modellanfrage eingestuft. Kleinkram geht an das kleine Modell (Haiku),
// richtige Arbeit bleibt beim Modell der Sitzung. Die Statuszeile zeigt,
// welches Modell die Antwort gegeben hat.

type Route = 'klein' | 'gross'
type Mode = 'auto' | Route
type Decision = { route: Route; why: string }

type Plan = {
  decision: Promise<Decision>
  decided?: Decision
  // Grund, falls eine Kleinkram-Antwort mitten im Zug ans große Modell ging.
  escalated?: string
  // Die Modelle, die in diesem Zug geantwortet haben, in Reihenfolge.
  models: string[]
}

const MODES: readonly Mode[] = ['auto', 'klein', 'gross']
// Werkzeuge, die echte Arbeit bedeuten: dann übernimmt das große Modell.
const WORK_TOOLS = new Set(['Edit', 'Write', 'NotebookEdit', 'MultiEdit', 'Agent', 'Task', 'Workflow'])
// So viele Modellanfragen darf das kleine Modell in einem Zug machen.
const MAX_SMALL_STEPS = 4
// Ab dieser Länge gilt eine Anfrage ohne Einstufung als richtige Arbeit.
const LONG_PROMPT = 1500
const CLASSIFY_TIMEOUT_MS = 5000

const CLASSIFIER = `Du sortierst Nachrichten an einen Coding-Assistenten (Claude Code) in zwei Klassen.

KLEIN: einfache Fragen und Erklärungen, Begriffe, kurze Nachschlage-Fragen, Smalltalk, Dank, kurze Rückfragen zur letzten Antwort, Formulierungen, kurze Übersetzungen, eine Datei nur ansehen oder kurz zusammenfassen, ein einzelnes harmloses Kommando ausführen.

GROSS: echte Arbeit: Code schreiben oder ändern, Fehler suchen, Debugging, Refactoring, mehrere Dateien, Architektur, Planung, Reviews, Tests, Recherche über mehrere Schritte, längere Texte schreiben, Sicherheitsfragen, und die Zustimmung zu einem vorher vorgeschlagenen Arbeitsschritt ("ja, mach das", "los").

Im Zweifel GROSS. Antworte mit genau einem Wort: KLEIN oder GROSS.`

type Context = {
  mode: Mode
  smallModel: string
  contextLimit: number
  contextTokens: number
  lastAnswerTail: string
}

// Stuft eine Anfrage ein. Kurze Wege zuerst, sonst fragt es das kleine Modell
// (ein paar Dutzend Tokens); im Zweifel und bei jedem Fehler: groß.
async function decide($: EngineInterface, text: string, ctx: Context): Promise<Decision> {
  if (ctx.mode !== 'auto') return { route: ctx.mode, why: `fest: ${ctx.mode === 'klein' ? 'klein' : 'groß'}` }
  const typed = text.trim()
  if (typed === '') return { route: 'gross', why: 'Fortsetzung' }
  if (typed.length > LONG_PROMPT) return { route: 'gross', why: 'lange Anfrage' }
  if (ctx.contextTokens > ctx.contextLimit) return { route: 'gross', why: 'großer Kontext' }

  const prompt =
    (ctx.lastAnswerTail === '' ? '' : `Ende der letzten Antwort des Assistenten:\n<<<\n${ctx.lastAnswerTail}\n>>>\n\n`) +
    `Neue Nachricht:\n<<<\n${typed}\n>>>`
  const asked = $.model
    .complete({ model: ctx.smallModel, system: CLASSIFIER, prompt, maxTokens: 8, effort: 'low' })
    .then(r => (r.isAnswered ? r.text : ''))
    .catch(() => '')
  const timeout = $.clock.sleep(CLASSIFY_TIMEOUT_MS).then(() => '')
  const label = (await Promise.race([asked, timeout])).toUpperCase()

  if (label.includes('KLEIN')) return { route: 'klein', why: 'Kleinkram' }
  if (label.includes('GROSS') || label.includes('GROß')) return { route: 'gross', why: 'richtige Arbeit' }
  return { route: 'gross', why: 'Einstufung unklar' }
}

export const register: Register = (on, options) => {
  const smallModel = typeof options.kleinesModell === 'string' && options.kleinesModell.trim() !== ''
    ? options.kleinesModell.trim()
    : 'haiku'
  const contextLimit = typeof options.kontextGrenze === 'number' ? options.kontextGrenze : 100_000

  let mode: Mode = 'auto'
  let mainTurn: string | undefined
  let lastAnswerTail = ''
  let contextTokens = 0
  const plans = new Map<string, Plan>()
  const tally = { klein: 0, gross: 0 }

  function addModel(plan: Plan, model: string | undefined) {
    if (model === undefined) return
    if (plan.models[plan.models.length - 1] !== model) plan.models.push(model)
  }

  function tallyText() {
    return `Sitzung: ${tally.klein}× klein · ${tally.gross}× groß`
  }

  on('session.start', async ($, e, next) => {
    const stored = await $.store.get('mode')
    if (typeof stored === 'string' && (MODES as readonly string[]).includes(stored)) mode = stored as Mode
    await $.command.register({
      name: 'kontingent',
      description: 'Modellwahl: /kontingent auto | klein | gross (ohne Angabe: Stand zeigen)',
    })
    $.ui.status(`◆ Kontingent-Schoner · Modus ${mode} · klein = ${smallModel}`)
    return next(e)
  })

  on('command.run', { command: 'kontingent' }, async ($, e) => {
    const wanted = e.args.trim().toLowerCase().replace('groß', 'gross')
    if (wanted === '') {
      return {
        text:
          `Modus: ${mode} · kleines Modell: ${smallModel} · Kontextgrenze: ${contextLimit} Tokens\n` +
          `${tallyText()}\n` +
          'Ändern mit /kontingent auto | klein | gross',
      }
    }
    if (!(MODES as readonly string[]).includes(wanted)) {
      return { text: `Unbekannter Modus „${e.args.trim()}“. Erlaubt: auto, klein, gross.` }
    }
    mode = wanted as Mode
    await $.store.set('mode', mode)
    $.ui.status(`◆ Kontingent-Schoner · Modus ${mode}`)
    const what = {
      auto: 'Jede Anfrage wird eingestuft: Kleinkram an das kleine Modell, richtige Arbeit an das große.',
      klein: `Alle Antworten kommen vom kleinen Modell (${smallModel}), bis du umschaltest.`,
      gross: 'Alle Antworten kommen vom großen Modell der Sitzung, bis du umschaltest.',
    }[mode]
    return { text: `Modus: ${mode}. ${what}` }
  })

  on('turn.start', ($, e, next) => {
    if (e.agentId === undefined) {
      mainTurn = e.turnId
      plans.set(e.turnId, {
        decision: decide($, e.text, { mode, smallModel, contextLimit, contextTokens, lastAnswerTail }),
        models: [],
      })
    }
    return next(e)
  })

  on('turn.step', async function* ($, e, next) {
    const plan = e.agentId === undefined ? plans.get(e.turnId) : undefined
    if (plan === undefined) return yield* next(e)

    plan.decided ??= await plan.decision
    const isSmall = plan.decided.route === 'klein' && plan.escalated === undefined
    if (plan.decided.route === 'klein' && !isSmall) {
      $.ui.status(`▸ hochgestuft (${plan.escalated}) · großes Modell arbeitet …`)
    } else {
      $.ui.status(isSmall ? `▸ ${smallModel} antwortet · ${plan.decided.why}` : `▸ großes Modell arbeitet · ${plan.decided.why}`)
    }

    const result = yield* next(isSmall ? { ...e, model: smallModel, effort: 'low' } : e)

    if (result.usage !== null) {
      addModel(plan, result.usage.model)
      contextTokens =
        result.usage.input_tokens +
        (result.usage.cache_read_input_tokens ?? 0) +
        (result.usage.cache_creation_input_tokens ?? 0)
    }
    if (isSmall && plan.escalated === undefined && e.index + 1 >= MAX_SMALL_STEPS && result.toolUses.length > 0) {
      plan.escalated = 'viele Schritte'
    }
    return result
  })

  // Will das kleine Modell Dateien ändern oder Agenten starten, gibt es den
  // Zug ans große Modell ab: der Aufruf wird abgelehnt, das große Modell sieht
  // den Grund und macht die Arbeit selbst.
  on('tool.call', ($, e, next) => {
    if (e.agentId !== undefined || mainTurn === undefined || !WORK_TOOLS.has(String(e.tool))) return next(e)
    const plan = plans.get(mainTurn)
    if (plan?.decided?.route !== 'klein' || plan.escalated !== undefined) return next(e)
    plan.escalated = `${String(e.tool)} nötig`
    return {
      deny:
        'Kontingent-Schoner: Diese Aufgabe ist mehr als Kleinkram und geht jetzt an das große Modell. ' +
        'Prüfe die Anfrage selbst und erledige sie vollständig; dieser Aufruf des kleinen Modells wurde nicht ausgeführt.',
    }
  }).catch(($, e, next) => next(e))

  on('turn.complete', ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    const plan = plans.get(e.turnId)
    plans.delete(e.turnId)
    if (mainTurn === e.turnId) mainTurn = undefined
    lastAnswerTail = e.answer.slice(-600)
    if (plan === undefined) return next(e)

    addModel(plan, e.usage?.model)
    const names = plan.models.map(prettyModel)
    const route = plan.decided?.route ?? 'gross'
    const used = plan.escalated !== undefined ? 'gross' : route
    tally[used] += 1

    const who = names.length === 0 ? 'kein Modell' : names.join(' → ')
    const why = plan.escalated !== undefined ? `hochgestuft: ${plan.escalated}` : plan.decided?.why ?? ''
    const mark = e.isAborted ? '○ abgebrochen' : '● Antwort von'
    $.ui.status(`${mark} ${who}${why === '' ? '' : ` (${why})`} · ${tallyText()}`)
    return next(e)
  })
}

// "claude-haiku-5-5" → "Haiku 5.5", "claude-opus-4-5-20251101" → "Opus 4.5"
function prettyModel(id: string): string {
  const m = /claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?![\d])/i.exec(id)
  const [, family, major, minor] = m ?? []
  if (family === undefined || major === undefined) return id
  const name = family.charAt(0).toUpperCase() + family.slice(1)
  return minor === undefined ? `${name} ${major}` : `${name} ${major}.${minor}`
}
