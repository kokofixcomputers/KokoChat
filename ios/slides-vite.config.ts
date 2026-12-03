import { defineConfig } from 'vite'
export default defineConfig({ build: { outDir: 'KokoChat/slides', emptyOutDir: true, minify: true, lib: { entry: 'slides-entry.ts', formats: ['iife'], name: 'KokoSlidesBundle', fileName: () => 'slides.js' }, rollupOptions: { output: { inlineDynamicImports: true } } } })
