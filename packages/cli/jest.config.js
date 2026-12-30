import { defineConfig } from 'jest'

export default defineConfig({
  cache: true,
  setupFilesAfterEnv: ['<rootDir>/tests/setup.ts'],
  transform: {
    '^.+\\.(t|j)sx?$': ['@oxsun/jest', { sourcemap: false }]
  },
  moduleNameMapper: {
    "^#/(.+)$": '<rootDir>/src/$1'
  }
})
