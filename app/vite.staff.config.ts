import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// The staff interface (login, managers, counselling, service screens), served under /app of the
// same Vercel project as the public site:
//   npm run build:site  ->  dist-site/       the public site at /
//                       ->  dist-site/app/   this app at /app
// Same .env.local as the rest of the project.
export default defineConfig({
  envDir: '..',
  base: '/app/',
  plugins: [react()],
  build: { outDir: 'dist-site/app', emptyOutDir: false },
});
