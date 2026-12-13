export type NeostagedTaskCommands = string | string[]

export interface NeostagedConfig {
  ignores?: string | string[]

  tasks?: Record<string, NeostagedTaskCommands>
}

export function defineConfig<T extends NeostagedConfig>(config: T): T {
  return config
}
