import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// The PUBLIC course site (clients, no login). A separate build for Cloudflare Pages:
//   npm.cmd run dev:site     -> http://localhost:5174
//   npm.cmd run build:site   -> the folder dist-site (upload / connect it to Cloudflare Pages)
// It reads the same .env.local (VITE_SUPABASE_URL + the publishable anon key) from the project folder.
export default defineConfig({
  root: 'site',
  envDir: '..',
  publicDir: 'public',
  plugins: [react()],
  server: { port: 5174, open: true },
  build: { outDir: '../dist-site', emptyOutDir: true },
});
