import { access } from 'node:fs/promises'
import { describe, expect, it } from 'vitest'

const root = new URL('../../', import.meta.url)

describe('direct fixed test account login', () => {
  it('does not expose the retired native test-session proxy routes', async () => {
    for (const file of [
      'server/api/auth/native-test-session/exchange.post.ts',
      'server/api/auth/native-test-session/authorize.post.ts',
      'server/utils/native-test-session-proxy.ts',
    ]) {
      await expect(access(new URL(file, root))).rejects.toMatchObject({ code: 'ENOENT' })
    }
  })
})
