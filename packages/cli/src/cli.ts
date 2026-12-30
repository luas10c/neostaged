#!/usr/bin/env node

import { resolve } from 'node:path'

import { createProgram } from './program.js'
import { getPackageInfo } from './package.js'
import { loadAddon } from './addon.js'

interface Options {
  cwd?: string
  config?: string
  list: boolean
  stash: boolean
  revert: boolean
  allowEmpty: boolean
}

const { version } = await getPackageInfo()

await createProgram()
  .name('neostaged')
  .description('Run commands against staged files')
  .version(version)
  .option('--cwd <path>', 'Run neostaged from a specific directory', (value) => resolve(value))
  .option('--config <path>', 'Use a specific neostaged config file')
  .option('--list', 'Print the staged files and exit')
  .option('--allow-empty', 'Allow empty commits when tasks revert all staged changes')
  .option('--no-stash', 'Disable the automatic backup snapshot')
  .option('--no-revert', 'Keep task modifications in the working tree on failure')
  .action<Options>(async (options) => {
    const addon = loadAddon()

    await addon.runAndExit({
      cwd: options.cwd ?? resolve('.'),
      config: options.config,
      list: options.list,
      color: Boolean(process.stdout.isTTY) && !('NO_COLOR' in process.env),
      stash: options.stash,
      revert: options.revert,
      allow_empty: options.allowEmpty,
    })
  })
  .parseAsync(process.argv)
