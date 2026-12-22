import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { describe, expect, it } from 'vitest'

interface EdgeOneHeaderRule {
  source: string
  headers: Array<{ key: string, value: string }>
}

const config = JSON.parse(readFileSync(fileURLToPath(new URL('../../../../edgeone.json', import.meta.url)), 'utf8')) as {
  cloudFunctions: { regions: { mainland: string[] } }
  buildCommand: string
  installCommand: string
  outputDirectory: string
  headers: EdgeOneHeaderRule[]
}
const appConfig = JSON.parse(readFileSync(fileURLToPath(new URL('../../edgeone.json', import.meta.url)), 'utf8')) as typeof config

describe('edgeOne monorepo build entry', () => {
  it('installs the workspace from the Nuxt application root and guards full-stack output', () => {
    expect(appConfig.installCommand).toBe('pnpm --dir ../.. install --frozen-lockfile')
    expect(appConfig.buildCommand).toBe('pnpm run build:edgeone')
    expect(appConfig.outputDirectory).toBe('.edgeone/assets')
    expect(config.buildCommand).toBe('pnpm run build:edgeone')
    expect(config.outputDirectory).toBe('apps/mobile/.edgeone/assets')
    expect(appConfig.cloudFunctions.regions.mainland).toEqual(['ap-guangzhou'])
    expect(config.cloudFunctions).toEqual(appConfig.cloudFunctions)
    expect(appConfig.headers).toEqual(config.headers)
  })
})

it('does not advertise any business API on the landing host', () => {
  expect(config.headers.some(rule => rule.source.startsWith('/api/'))).toBe(false)
})
