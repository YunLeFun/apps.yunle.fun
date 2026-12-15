import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'

const require = createRequire(import.meta.url)
const installerRequire = createRequire(require.resolve('electron-installer-common'))
const asarRequire = createRequire(installerRequire.resolve('@electron/asar'))
const archiveGlob = asarRequire('glob') as {
  glob: (pattern: string, options: object) => Promise<string[]>
  sync: (pattern: string, options: object) => string[]
}
const asar = installerRequire('@electron/asar') as {
  createPackageWithOptions: (source: string, destination: string, options: object) => Promise<void>
  listPackage: (archive: string) => string[]
}
const tracerRequire = createRequire(require.resolve('@vercel/nft'))
const modernGlob = tracerRequire('glob') as { glob: (pattern: string, options: object) => Promise<string[]> }
const { Minimatch } = require('minimatch') as {
  Minimatch: new (pattern: string, options: object) => { set: unknown[] }
}

let directory: string

beforeEach(async () => {
  directory = await mkdtemp(join(tmpdir(), 'yunle-glob-compat-'))
  await mkdir(join(directory, 'input', 'nested'), { recursive: true })
  await writeFile(join(directory, 'input', 'index.js'), 'export const value = 1\n')
  await writeFile(join(directory, 'input', 'nested', 'note.txt'), 'unpacked content')
  await writeFile(join(directory, 'input', '.hidden.txt'), 'hidden content')
})
afterEach(async () => {
  await rm(directory, { recursive: true, force: true })
})

describe('security-updated file matching consumers', () => {
  it('supports Electron archive traversal with both promise and synchronous APIs', async () => {
    const options = { cwd: join(directory, 'input'), nodir: true }
    expect(archiveGlob.sync('**/*.{js,txt}', options).sort()).toEqual(['index.js', 'nested/note.txt'])
    const paths = await archiveGlob.glob('**/*.txt', { ...options, dot: true })
    expect(paths.sort()).toEqual(['.hidden.txt', 'nested/note.txt'])
  })

  it.each([{ unpack: '**/*.txt' }, { unpackDir: '**/nested' }])('packs a real legacy ASAR archive with %o', async (options) => {
    const archive = join(directory, 'application.asar')
    await asar.createPackageWithOptions(join(directory, 'input'), archive, options)
    expect(asar.listPackage(archive)).toContain('/index.js')
    expect(await readFile(`${archive}.unpacked/nested/note.txt`, 'utf8')).toBe('unpacked content')
  })

  it('preserves the Nitro file tracer promise API and bounds pattern preprocessing', async () => {
    const paths = await modernGlob.glob('**/*.txt', { cwd: join(directory, 'input'), nodir: true, dot: true })
    expect(paths.sort()).toEqual(['.hidden.txt', 'nested/note.txt'])
    expect(() => new Minimatch(Array.from({ length: 8 }).fill('**/../a/b').join('/'), {
      optimizationLevel: 2,
      braceExpandMax: 8,
    })).toThrow(RangeError)
  })
})
