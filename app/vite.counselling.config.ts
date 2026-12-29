import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  base: '/',
  plugins: [react()],
  define: { 'import.meta.env.VITE_STAFF_PORTAL': JSON.stringify('counselling') },
  build: { outDir: 'dist-counselling', emptyOutDir: true },
});
