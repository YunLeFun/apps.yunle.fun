import { createError } from 'h3'

const signupId = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

export interface TeamSignupSnapshot {
  schemaVersion: 1
  signupId: string
  title: string
  capacity: number
  memberCount: number
  joined: boolean
  revision: number
}

export function validateSignupId(id: string | undefined): string {
  if (!id || id.length !== 36 || !signupId.test(id))
    throw createError({ statusCode: 400, message: '无效的组队报名编号' })
  return id
}
