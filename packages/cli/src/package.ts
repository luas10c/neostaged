import { readFile } from 'node:fs/promises'
import { resolve } from 'node:path'

export interface PackageInfo {
  name: string
  version: string
}

export async function getPackageInfo(): Promise<PackageInfo> {
  try {
    const path = resolve(import.meta.dirname, '..', 'package.json')
    const json = JSON.parse(await readFile(path, 'utf8')) as Partial<PackageInfo>
    return { name: json.name ?? 'neostaged', version: json.version ?? '0.0.0' }
  } catch {
    return { name: 'neostaged', version: '0.0.0' }
  }
}
