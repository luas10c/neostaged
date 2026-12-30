import { spawnSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

import { afterAll, beforeAll, describe, expect, it } from '@jest/globals'

const addonPath = resolve(import.meta.dirname, '..', '..', '..', 'zig-out', 'neostaged-unknown.node')

describe('tasks inherit the user PATH', () => {
  let rootDir: string
  let repoDir: string
  let customBinDir: string

  beforeAll(() => {
    if (process.platform === 'win32') return

    rootDir = mkdtempSync(join(tmpdir(), 'neostaged-path-'))
    repoDir = join(rootDir, 'repo')
    customBinDir = join(rootDir, 'custom-bin')
    mkdirSync(repoDir, { recursive: true })
    mkdirSync(customBinDir, { recursive: true })

    const fakeTool = join(customBinDir, 'neostaged-fake-tool')
    writeFileSync(
      fakeTool,
      '#!/bin/sh\nprintf %s "$PATH" > "$NEOSTAGED_FAKE_PATH_OUT"\n'
    )
    chmodSync(fakeTool, 0o755)

    writeFileSync(
      join(repoDir, 'neostaged.json'),
      JSON.stringify({ tasks: { '**/*.txt': ['neostaged-fake-tool'] } })
    )
    writeFileSync(join(repoDir, 'a.txt'), 'hello\n')

    const git = (args: string[]) =>
      spawnSync('git', args, { cwd: repoDir, encoding: 'utf8' })
    git(['init', '-q'])
    git(['config', 'user.email', 'test@example.com'])
    git(['config', 'user.name', 'test'])
    git(['add', 'a.txt', 'neostaged.json'])
  }, 30000)

  afterAll(() => {
    if (rootDir) rmSync(rootDir, { recursive: true, force: true })
  })

  it('invokes a task by name via the inherited PATH and prepends node_modules/.bin', () => {
    if (process.platform === 'win32') return

    const script = `
      const addon = require(${JSON.stringify(addonPath)})
      addon.runAsync({ cwd: ${JSON.stringify(repoDir)}, color: false, stash: false, revert: false }).then((ok) => process.exit(ok ? 0 : 1))
    `
    const result = spawnSync(process.execPath, ['-e', script], {
      cwd: repoDir,
      encoding: 'utf8',
      env: {
        ...process.env,
        PATH: `${customBinDir}:${process.env.PATH ?? ''}`,
        NEOSTAGED_FAKE_PATH_OUT: join(repoDir, 'path-out.txt')
      }
    })

    expect(result.status).toBe(0)

    const taskPath = readFileSync(join(repoDir, 'path-out.txt'), 'utf8')
    const entries = taskPath.split(':')
    expect(entries).toContain(customBinDir)
    expect(entries[0]).toBe(join(repoDir, 'node_modules', '.bin'))
  }, 30000)
})
