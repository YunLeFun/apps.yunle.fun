import type { BoardSnapshot } from './conversation-boards'
import { createError } from 'h3'
import { validateSignupId } from './team-signups'

export type CardType = 'team.signup' | 'play.board'

export interface CardReference {
  type: CardType
  instanceId: string
}

export interface CardAction {
  label: string
  enabled: boolean
}

export type CardComponent
  = { kind: 'title' | 'text', field: string }
    | { kind: 'seats', filled: string, total: string }
    | { kind: 'button', action: string }
    | { kind: 'gomoku', field: string, action: string }

export interface CardSnapshot {
  schemaVersion: 1
  reference: CardReference
  revision: number
  finished: boolean
  fallbackText: string
  template: { schemaVersion: 1, components: CardComponent[] }
  data: Record<string, string | number | BoardSnapshot>
  actions: Record<string, CardAction>
}

export function cardReference(type: string | undefined, id: string | undefined): CardReference {
  if (type !== 'team.signup' && type !== 'play.board')
    throw createError({ statusCode: 404, message: '找不到这张卡片' })
  return { type, instanceId: validateSignupId(id) }
}
