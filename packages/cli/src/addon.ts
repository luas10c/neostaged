import { createRequire } from 'node:module'
import { resolve } from 'node:path'

const require = createRequire(import.meta.url)

export interface AddonOptions {
  cwd: string
  config?: string
  list: boolean
  color: boolean
  stash: boolean
  revert: boolean
  allow_empty: boolean
}

interface NativeAddon {
  /** Runs on a background thread. Resolves to `true` on success. */
  runAsync: (options: AddonOptions) => Promise<boolean>
}

export interface Addon extends NativeAddon {
  /** Runs asynchronously and exits the process with 0 on success or 1 on failure. */
  runAndExit: (options: AddonOptions) => Promise<never>
}

function isMusl(): boolean {
  if (process.platform !== 'linux') return false
  try {
    const report = (process.report?.getReport?.() as { header?: { glibcVersionRuntime?: string } } | undefined)
    return !report?.header?.glibcVersionRuntime
  } catch {
    return false
  }
}

function getTarget(): string {
  const { platform, arch } = process

  if (platform === 'darwin') {
    if (arch === 'arm64') return 'darwin-arm64'
    if (arch === 'x64') return 'darwin-x64'
  }

  if (platform === 'win32') {
    if (arch === 'arm64') return 'win32-arm64-msvc'
    if (arch === 'ia32') return 'win32-ia32-msvc'
    if (arch === 'x64') return 'win32-x64-msvc'
  }

  if (platform === 'linux') {
    const musl = isMusl() ? 'musl' : 'gnu'
    if (arch === 'x64') return `linux-x64-${musl}`
    if (arch === 'arm64') return `linux-arm64-${musl}`
    if (arch === 'arm') return 'linux-arm-gnueabihf'
    if (arch === 'ppc64') return 'linux-ppc64-gnu'
    if (arch === 's390x') return 'linux-s390x-gnu'
  }

  throw new Error(`Unsupported platform: ${platform} ${arch}`)
}

function loadNativeAddon(): NativeAddon {
  const localAddonPath = resolve(import.meta.dirname, '..', 'bin', 'neostaged.node')
  try {
    return require(localAddonPath) as NativeAddon
  } catch {
    const target = getTarget()
    const packageName = `@neostaged/neostaged-${target}`

    try {
      return require(packageName) as NativeAddon
    } catch (err) {
      const reason = err instanceof Error ? err.message : String(err)
      throw new Error(`Failed to load native binary package (${packageName}): ${reason}`, { cause: err })
    }
  }
}

export function loadAddon(): Addon {
  const native = loadNativeAddon()

  return {
    runAsync: (options) => native.runAsync(options),
    async runAndExit(options) {
      const ok = await native.runAsync(options)
      process.exit(ok ? 0 : 1)
    },
  }
}
