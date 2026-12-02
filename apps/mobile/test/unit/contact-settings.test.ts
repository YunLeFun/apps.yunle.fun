import { describe, expect, it } from 'vitest'
import { contactSettingsUrl } from '../../app/utils/contactSettings'

describe('contact settings handoff', () => {
  it('keeps the original UID in the fragment on the fixed issuer', () => {
    const uid = 'Legacy/A?with=Case#x'
    for (const channel of ['phone', 'email'] as const) {
      const url = new URL(contactSettingsUrl('postgres', uid, channel)!)
      expect(url.origin + url.pathname).toBe('https://auth.yunle.fun/account/contacts')
      expect(url.search).toBe('')
      expect(Object.fromEntries(new URLSearchParams(url.hash.slice(1)))).toEqual({ uid, channel })
    }
  })
  it('requires the native writer and an existing signed-in UID', () => {
    for (const mode of ['cloudbase', 'frozen', '', 'invalid'])
      expect(contactSettingsUrl(mode, 'Legacy-A', 'email')).toBeUndefined()
    expect(contactSettingsUrl('postgres', undefined, 'phone')).toBeUndefined()
  })
})
