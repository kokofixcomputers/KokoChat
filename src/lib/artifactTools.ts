/** Reading and changing an artifact made earlier in the chat, so an update does not mean writing it all again. */
import { useStore } from '../store'
import type { Artifact, Message } from '../types'
import { chartProblem } from './chartSpec'
import type { ToolDef } from './tools'

const obj = (properties: Record<string, unknown>, required: string[] = []) => ({ type: 'object', properties, required, additionalProperties: false })

export const ARTIFACT_TOOLS: ToolDef[] = [
  {
    name: 'read_artifact',
    description: 'Read the current content of an artifact from this conversation by id. Long ones come in parts: pass offset to continue.',
    parameters: obj({ id: { type: 'string' }, offset: { type: 'number' } }, ['id']),
  },
  {
    name: 'edit_artifact',
    description: 'Change part of an existing artifact by replacing exact pieces of its text. Much better than creating it again. Each old_string must match the current content exactly, once (or set replace_all). Read it first if you are not sure.',
    parameters: obj({
      id: { type: 'string' },
      edits: { type: 'array', items: obj({ old_string: { type: 'string' }, new_string: { type: 'string' }, replace_all: { type: 'boolean' } }, ['old_string', 'new_string']) },
      title: { type: 'string', description: 'Only to rename it.' },
    }, ['id', 'edits']),
  },
]
export const isArtifactTool = (n: string) => n === 'read_artifact' || n === 'edit_artifact'

/** The newest version of an artifact, looking at the reply being written first. */
export function findArtifact(chatId: string, id: string, draft?: Message): Artifact | undefined {
  const here = draft?.artifacts?.find((a) => a.id === id)
  if (here) return here
  const c = useStore.getState().chats.find((x) => x.id === chatId)
  for (let i = (c?.messages.length ?? 0) - 1; i >= 0; i--) {
    const a = c!.messages[i].artifacts?.find((x) => x.id === id)
    if (a) return a
  }
  // a helper works on its topic's artifacts
  return c?.sub ? findArtifact(c.sub.parentId, id) : undefined
}

export function applyEdits(content: string, edits: { old_string?: unknown; new_string?: unknown; replace_all?: unknown }[]) {
  let out = content
  edits.forEach((e, i) => {
    const from = String(e.old_string ?? ''), to = String(e.new_string ?? '')
    if (!from) throw new Error(`Edit ${i + 1}: old_string is empty.`)
    const n = out.split(from).length - 1
    if (!n) throw new Error(`Edit ${i + 1}: old_string was not found. Call read_artifact and copy the text exactly. Nothing was changed.`)
    if (n > 1 && !e.replace_all) throw new Error(`Edit ${i + 1}: old_string appears ${n} times. Include more surrounding text, or set replace_all. Nothing was changed.`)
    out = out.split(from).join(to)
  })
  return out
}

const PART = 16_000
export function runArtifactTool(name: string, a: Record<string, any>, ctx: { chatId: string; message: Message }): { output: string; artifact?: Artifact } {
  const cur = findArtifact(ctx.chatId, String(a.id ?? ''), ctx.message)
  if (!cur) throw new Error('There is no artifact with that id in this conversation.')
  if (name === 'read_artifact') {
    const from = Math.max(0, Number(a.offset) || 0), part = cur.content.slice(from, from + PART)
    return { output: `"${cur.title}" (${cur.kind}, version ${cur.version}, ${cur.content.length} characters)${from + PART < cur.content.length ? `; continue with offset ${from + PART}` : ''}:\n${part}` }
  }
  if (!Array.isArray(a.edits) || !a.edits.length) throw new Error('edits is required.')
  const content = applyEdits(cur.content, a.edits)
  if (cur.kind === 'chart') {
    let problem: string | null
    try { problem = chartProblem(JSON.parse(content)) } catch (e: any) { problem = `Not valid JSON: ${e.message}` }
    if (problem) throw new Error(`That would break the chart. ${problem} Nothing was changed.`)
  }
  const artifact: Artifact = { ...cur, content, title: a.title ? String(a.title) : cur.title, version: cur.version + 1 }
  return { output: `Updated "${artifact.title}" to version ${artifact.version} (${a.edits.length} edit${a.edits.length === 1 ? '' : 's'}).`, artifact }
}
