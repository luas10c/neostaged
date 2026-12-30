import { defineConfig } from 'neostaged/config'

export default defineConfig({
  tasks: {
    '**/*.zig': ['zig fmt --check']
  }
})
