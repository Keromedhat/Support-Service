# Support Service and Counselling

This repository contains the web app for the Support Service courses and counselling system. The app uses Supabase for data and staff sign-in.

The public site is live at [support-service-ecru.vercel.app](https://support-service-ecru.vercel.app/). The app source and build configuration are in `app/`.

## What's here

- A public bilingual site for courses, session requests, and counsellor applications.
- Staff portals for Support Service, Counselling, and Manager. The Manager portal includes the combined dashboard.
- Supabase migrations, install bundles, and local database tests.

## Run checks and builds

In `app/`, copy `.env.example` to `.env.local` and set `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (the publishable/anon key), and `VITE_STAFF_LOGIN_DOMAIN` for your project. Do not put a Supabase service-role key or a Gemini secret in browser environment variables.

```sh
cd app
npm install
npm run check
npm run build:site
npm run build:staff-sites
```

There are two build commands:

- `npm run build:site` builds the public site and the combined staff app under `dist-site/` (the staff app is served at `/app/`).
- `npm run build:staff-sites` builds the separate Support Service, Counselling, and Manager portals in `dist-service/`, `dist-counselling/`, and `dist-manager/`.

For local development, `npm run dev` starts the staff app and `npm run dev:site` starts the public site.

## Supabase database

For an existing project, inspect its current schema and backups, then apply only the migrations that have not already run, in filename order from `supabase/migrations/`. Do not edit or rerun a migration already applied to that database.

For a new project, review the SQL bundles in `install/` and its `README.md` before use. `python tools/build_install.py` generates the bundles from this repository; it does not connect to Supabase or run SQL. The local tests are in `db/tests/`. Use the documented local rebuild scripts only with a disposable local database.

## Assistant function

The course assistant function is in `supabase/functions/course-assistant/`. See `supabase/functions/README.md` for setup. Keep function secrets such as `GEMINI_API_KEY` on the server, not in the browser or source control.
