class ProgramExit extends Error {
  constructor(
    public readonly code: number,
    message = '',
  ) {
    super(message)
  }
}

interface OptionDefinition {
  long: string
  short?: string
  key: string
  description: string
  takesValue: boolean
  negate: boolean
  usage: string
  parser?: (value: string) => unknown
}

function camelCase(value: string): string {
  return value.replace(/-([a-z])/g, (_, char: string) => char.toUpperCase())
}

function parseFlags(flags: string): Omit<OptionDefinition, 'description' | 'parser'> {
  const tokens = flags.split(/[\s,|]+/).filter(Boolean)
  const long = tokens.find((token) => token.startsWith('--'))
  if (!long) throw new Error(`Invalid option flags: ${flags}`)

  const short = tokens.find((token) => /^-[^-]/.test(token))
  const takesValue = tokens.some((token) => /^[<[]/.test(token))
  const negate = long.startsWith('--no-')
  const key = camelCase(long.slice(negate ? 5 : 2))
  const usage = [short, long, ...tokens.filter((token) => /^[<[]/.test(token))].filter(Boolean).join(' ')

  return { long, short, key, takesValue, negate, usage: short ? `${short}, ${usage.slice(short.length + 1)}` : usage }
}

export class Program {
  #name = ''
  #description = ''
  #version = ''
  #options: OptionDefinition[] = []
  #values: Record<string, unknown> = {}
  #action?: (options: never) => void | Promise<void>

  name(name: string): this {
    this.#name = name
    return this
  }

  description(description: string): this {
    this.#description = description
    return this
  }

  version(version: string): this {
    this.#version = version
    return this
  }

  option(flags: string, description: string, parser?: (value: string) => unknown): this {
    const definition = { ...parseFlags(flags), description, parser }
    this.#options.push(definition)
    // `--no-x` defaults to true, every other flag without value defaults to false
    if (definition.negate) this.#values[definition.key] ??= true
    else if (!definition.takesValue) this.#values[definition.key] ??= false
    return this
  }

  action<T = Record<string, unknown>>(handler: (options: T) => void | Promise<void>): this {
    this.#action = handler as (options: never) => void | Promise<void>
    return this
  }

  opts<T = Record<string, unknown>>(): T {
    return { ...this.#values } as T
  }

  helpInformation(): string {
    const entries = [
      ...this.#options.map((option) => [option.usage, option.description]),
      ['-h, --help', 'Print help'],
      ...(this.#version ? [['-V, --version', 'Print version']] : []),
    ]
    const width = Math.max(...entries.map(([usage]) => usage.length)) + 2
    const lines = entries.map(([usage, description]) => `  ${usage.padEnd(width)}${description}`)
    return `\n${this.#name}\n\n${this.#description}\n\nOptions:\n${lines.join('\n')}\n`
  }

  /**
   * Parses a full argv (including the node and script entries) and runs the action,
   * like commander's `parseAsync`. Errors and exit codes are handled here.
   */
  async parseAsync(argv: string[] = process.argv): Promise<this> {
    try {
      this.#parse(argv.slice(2))
      await this.#action?.(this.opts() as never)
    } catch (err) {
      if (err instanceof ProgramExit) {
        if (err.message) console.error(err.message)
        process.exit(err.code)
      }
      console.error(err instanceof Error ? err.message || err : err)
      process.exit(1)
    }

    return this
  }

  #parse(args: string[]): void {
    for (let i = 0; i < args.length; i++) {
      const arg = args[i]

      if (arg === '-h' || arg === '--help') {
        console.log(this.helpInformation())
        throw new ProgramExit(0)
      }
      if (this.#version && (arg === '-V' || arg === '--version')) {
        console.log(this.#version)
        throw new ProgramExit(0)
      }

      const option = this.#options.find((o) => o.long === arg || o.short === arg)
      if (!option) throw new ProgramExit(1, `Unknown argument: ${arg}`)

      if (option.takesValue) {
        const value = args[++i]
        if (value === undefined) throw new ProgramExit(1, `Missing value for ${arg}`)
        this.#values[option.key] = option.parser ? option.parser(value) : value
      } else {
        this.#values[option.key] = !option.negate
      }
    }
  }
}

export function createProgram(): Program {
  return new Program()
}
