import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'

describe('native deep links', () => {
  it('declares the workshop path in the deployed AASA file', () => {
    const association = JSON.parse(readFileSync(
      new URL('../../public/.well-known/apple-app-site-association', import.meta.url),
      'utf8',
    ))
    const paths = association.applinks.details.flatMap(
      (detail: { components?: Array<{ '/': string }> }) =>
        detail.components?.map(component => component['/']) || [],
    )

    expect(paths).toContain('/w/*')
    expect(paths).toContain('/ulink/*')
    expect(paths.indexOf('/ulink/support/*')).toBeGreaterThanOrEqual(0)
    expect(paths.indexOf('/ulink/support/*')).toBeLessThan(paths.indexOf('/ulink/*'))
    expect(association.applinks.details).toContainEqual({
      appIDs: ['QT792GAY4C.fun.yunle.www'],
      components: [{ '/': '/ulink/support/*', 'exclude': true }],
    })
    expect(association.applinks.details).toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          appIDs: expect.any(Array),
          components: expect.any(Array),
        }),
      ]),
    )
    expect(association.applinks.details).not.toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          appIDs: expect.any(Array),
          paths: expect.any(Array),
        }),
      ]),
    )
  })

  it('serves the AASA file with a JSON content type on EdgeOne', () => {
    const edgeone = JSON.parse(readFileSync(
      new URL('../../../../edgeone.json', import.meta.url),
      'utf8',
    ))
    const rule = edgeone.headers.find(
      (item: { source?: string }) =>
        item.source === '/.well-known/apple-app-site-association',
    )

    expect(rule?.headers).toContainEqual({
      key: 'Content-Type',
      value: 'application/json; charset=utf-8',
    })
  })
})
