#!/usr/bin/env node

import { access, readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const outputDir = fileURLToPath(new URL('../.output/server/', import.meta.url))
const packageJsonPath = resolve(outputDir, 'package.json')
const forbiddenRuntimeDependencies = [
  '@cloudbase/node-sdk',
  '@cloudbase/js-sdk',
]

const packageJson = JSON.parse(await readFile(packageJsonPath, 'utf8'))
const dependencies = {
  ...(packageJson.dependencies || {}),
  ...(packageJson.devDependencies || {}),
}

for (const dependency of forbiddenRuntimeDependencies) {
  if (dependencies[dependency]) {
    throw new Error(
      `Forbidden CloudBase SDK ${dependency} found in .output/server/package.json.`,
    )
  }

  const modulePath = resolve(outputDir, 'node_modules', dependency)
  const exists = await access(modulePath).then(() => true, () => false)
  if (exists) {
    throw new Error(
      `Forbidden CloudBase SDK ${dependency} directory found in .output/server/node_modules.`,
    )
  }
}

console.log('✓ Server runtime output verified free of CloudBase SDK dependencies')
