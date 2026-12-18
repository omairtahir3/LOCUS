/// <reference types="vitest/config" />
import { defineConfig } from 'vitest/config'
import react from '@vitejs/plugin-react'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  // Smoke tests: render the key screens in jsdom and assert the important text
  // and shape, with the network and browser-only bits (axios, contexts, the
  // Leaflet map) stubbed. Not end-to-end; this just catches a screen that
  // throws on mount or stops showing what it is for.
  test: {
    environment: 'jsdom',
    globals: true,
    setupFiles: './vitest.setup.js',
    include: ['src/**/*.{test,spec}.{js,jsx}'],
    css: false,
  },
  build: {
    rollupOptions: {
      output: {
        /**
         * Split the dependencies that never change away from the app code
         * that changes every deploy.
         *
         * Everything outside the lazy route chunks was landing in one 388 KB
         * `index` file: React, the router, every lucide icon the app imports
         * and socket.io, together with our own code. Edit one component and a
         * returning visitor re-downloads all of it, because the hash of the
         * whole bundle changes.
         *
         * React and react-dom stay in ONE chunk on purpose. Splitting them
         * apart is the usual way to break a build like this: react-dom
         * evaluates against react at module scope, so if the loader gets them
         * in the wrong order the app dies before it renders.
         *
         * This changes nothing about first load -- the same bytes arrive,
         * just in four files instead of one. It is repeat visits that get
         * faster, which for a dashboard somebody opens every day is the visit
         * that matters.
         */
        manualChunks(id) {
          if (!id.includes('node_modules')) return
          if (id.includes('react-router') || id.includes('@remix-run')) return 'router'
          if (/[\\/]node_modules[\\/](react|react-dom|scheduler)[\\/]/.test(id)) return 'react'
          if (id.includes('lucide-react')) return 'icons'
          if (id.includes('socket.io') || id.includes('engine.io')) return 'socket'
        },
      },
    },
  },
})
