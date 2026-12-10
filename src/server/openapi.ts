import { readFileSync } from 'node:fs'
import { findPackageJSON } from 'node:module'
import { dirname, join } from 'node:path'

const packageFile = findPackageJSON(import.meta.url)!
export const serverVersion: string = JSON.parse(readFileSync(packageFile, 'utf8')).version
export const openApi = readFileSync(join(dirname(packageFile), 'docs/openapi.json'), 'utf8')
