import { createError } from 'h3'

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

export type BoardSeat = 'black' | 'white'

export interface BoardScene {
  schemaVersion: 1
  size: number
  palette: { board: string, grid: string, black: string, white: string }
  interaction: { gesture: 'drag-to-place', action: 'place' }
}

export interface BoardPiece {
  row: number
  column: number
  color: BoardSeat
}

export interface BoardSnapshot {
  schemaVersion: 1
  boardId: string
  scene: BoardScene
  revision: number
  status: 'waiting' | 'playing' | 'won' | 'draw'
  seat: BoardSeat | null
  turn: BoardSeat | null
  winner: BoardSeat | null
  pieces: BoardPiece[]
}

export function boardId(id: string | undefined): string {
  if (typeof id !== 'string' || id.length !== 36 || !uuid.test(id))
    throw createError({ statusCode: 400, message: '棋盘编号无效', data: { code: 'BOARD_INVALID' } })
  return id
}
