# Merged Support Service and Counselling System

This repository is a source package for a merged courses and counselling system. The work here is local; it has not been deployed or applied to a hosted Supabase project.

## What is included

- One shared `prg.persons` identity table. Counselling beneficiaries and counsellors keep a `person_id` link so a person can appear in both services without needing two profiles.
- Courses, rounds, applications, attendance, counselling sessions and attendance, counsellors, and beneficiaries.
- One `fin.ledger_entries` cash ledger. The department identifies each entry as Support Service, Counselling, or Shared. Counselling cash expenses can be tagged with practical items such as electricity, water, rent, office supplies, session supplies, course supplies, cleaning, printing, maintenance, transport, hospitality, bank fees, and other expenses.
- A public site with the original bilingual About/programme pages, course applications, session requests, counsellor applications, and the Gemini-backed assistant.
- Staff review queues for course applications and the two counselling forms. A counselling request remains an intake record until staff follows up; it does not silently create a booking, beneficiary, or counsellor profile.
- Three staff builds: Support Service, Counselling, and Manager. The manager build contains the combined dashboard. The counselling dashboard exports Excel and HTML; manager dashboards already support those exports.
- n8n is not part of the current counselling workflow. The database and web app use the local session and finance rules directly.

## Database changes

Apply the files in `supabase/migrations/` in filename order only to the intended project and after reviewing its current schema and backups. The newest migration is `20261228001000_merge_81_intakes_and_expense_items.sql`. No migration has been run against a hosted project from this workspace.

For a fresh project, `install/3_merge.sql` is generated from the migration folder by `python tools/build_install.py`. The same command regenerates the three baseline install bundles. `install/README.md` describes the bundle contents; review those instructions against the target project before any installation.

## Local setup and builds

In `app/`, create `.env.local` from `.env.example` and fill `VITE_SUPABASE_URL` and the publishable/anon key for your own project. Never put a Supabase service role key or a Gemini key in browser environment variables.

```sh
npm install
npm run check
npm run build:site
npm run build:staff-sites
```

The separate staff outputs are `app/dist-service/`, `app/dist-counselling/`, and `app/dist-manager/`. `build:site` creates the public site and the all-in-one staff app for compatibility. Every deployed single-page app needs a history fallback to its `index.html`.

## Gemini assistant

The assistant source is `supabase/functions/course-assistant/index.ts`. It reads public course, round, and counsellor data through API views and uses Gemini only for responses that need it. Configure `GEMINI_API_KEY` as a Supabase Edge Function secret. Keep it out of `.env.local`, source control, and the browser. `LLM_MODEL` can be set as a function secret; otherwise the source default is used. The function has not been deployed or tested against a live key in this workspace.

## Tests and limits

The current SQL checks are in `db/tests/`; `db/rebuild_local.ps1` recreates a local database, applies all migrations, and runs those checks. It drops and recreates the local database named `supportservice_dev`, so use it only with a disposable local PostgreSQL 17 instance and a local `.env.local`. The original rober test suite is kept in `db/tests_rober_reference/` for comparison and is not run automatically.

This workspace does not contain `app/node_modules`, a configured Supabase URL/key, or a running local PostgreSQL server. Do not treat static source inspection or package generation as a live integration test. The web build and SQL suite still need to run in an environment with their dependencies and database available.
