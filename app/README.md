# Support Service + Counselling web app

This Vite app has a public site and staff portals. It uses Supabase for data and staff sign-in. The public site is live at [support-service-ecru.vercel.app](https://support-service-ecru.vercel.app/).

## Set up

Create `.env.local` from `.env.example` and set `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (the publishable/anon key), and `VITE_STAFF_LOGIN_DOMAIN` for your project. Do not put a Supabase service-role key or Gemini secret in browser environment variables.

```sh
npm install
npm run dev
```

`npm run dev` starts the staff app at `http://localhost:5173`. To run the public site locally, use `npm run dev:site` at `http://localhost:5174`.

## Build

```sh
npm run check
npm run build:site
npm run build:staff-sites
```

- `build:site` creates the public site and combined staff app under `dist-site/`; the staff app is served at `/app/`.
- `build:staff-sites` builds the Support Service, Counselling, and Manager portals separately in `dist-service/`, `dist-counselling/`, and `dist-manager/`.

## Database

Migrations are in `../supabase/migrations/` and are applied in filename order. For an existing database, inspect its schema and backup, then apply only migrations that have not already run. Never edit or rerun an applied migration.

The install bundles are in `../install/`; see `../install/README.md` before using them. `python ../tools/build_install.py` generates local SQL bundles and does not connect to Supabase or execute SQL. Local tests are in `../db/tests/`. Use the rebuild scripts only with a disposable local database.

## Main folders

- `site/`: public website source.
- `src/`: shared app and staff portal source.
- `../supabase/functions/`: Supabase Edge Functions.
