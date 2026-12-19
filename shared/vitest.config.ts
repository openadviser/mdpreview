import { defineConfig } from 'vitest/config'

export default defineConfig({
  test: {
    include: ['test/**/*.test.ts'],
    environment: 'node',
    // Without this, `import ... from '*.css?raw'` yields '' (vitest stubs CSS by
    // default) — the print.css belt-and-suspenders test asserts on the real text.
    css: true,
  },
})
