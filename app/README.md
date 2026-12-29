# Support Service + Counselling — web version

The website version of the Support Service system: **Supabase** (database + sign-in) and **Vercel** (the two websites: `vercel.json` gives both of them the SPA rewrite).

## Folders

| Folder | What is inside |
|---|---|
| `../supabase/migrations/` | The database, as numbered files. They live at the repo root. They always run in name order. **Never edit a file that is already online**: add a new numbered file instead. |
| `../db/local/` | LOCAL ONLY: a small copy of the Supabase sign-in parts, so the database can be tested on this PC. Never run it on Supabase. |
| `../db/tests/` | Tests. Each one runs inside a transaction and undoes everything at the end. |
| `../tools/rebuild.sh` | Rebuilds the local practice database from zero and runs every migration in order. |

## The database in one picture

```
website ──► api (views to READ, functions to DO)  ──► rules (lkp, sst, prg, cns, fin, stg, logs) ──► tables
             │  checks who is signed in                  checks what is allowed                     Row Level Security on,
             │  and what part they may open              returns {ok, code, msg}                     no direct access
```

* `anon` (not signed in) can only read `api.public_open_choices`.
* `authenticated` (signed-in staff) can use every `api` view and function; each one checks the user's part
  (Service / Counselling / Manager).
* `service_role` (the website's server part) can use only the `api.server_*` functions:
  creating a login, finishing a password reset, the public request form.

## Run the migrations on this PC

From the repo root:

```bash
bash tools/rebuild.sh
```

It starts a scratch PostgreSQL under `/tmp/pgdata`, runs the centre baseline, then every file in `supabase/migrations/` in order, and stops at the first failure. It needs PostgreSQL and Python's `pgserver`.

## Put the database online (Supabase)

1. Supabase dashboard → **Project Settings → Data API → Exposed schemas**: add `api`.
2. In PowerShell, in this folder:
   ```powershell
   npx supabase login
   npx supabase link --project-ref <your-project-ref>
   npx supabase db push
   ```

## The website

```powershell
npm.cmd install        # once, after downloading the project
npm.cmd run dev        # starts the website on this PC: http://localhost:5173
```

Needs in `.env.local`: `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (the **publishable** key, never the secret key)
and `VITE_STAFF_LOGIN_DOMAIN` (see `.env.example`).

| Folder | What is inside |
|---|---|
| `src/lib/` | Connection to Supabase, sign-in logic, English + Arabic texts (`i18n.tsx`) |
| `src/components/` | Shared pieces: page frame and menu, fields, buttons |
| `src/pages/` | The screens |
| `src/styles.css` | The look. The colours are at the top (logo blue and red) |
| `public/logo.png` | Put the organization's logo here (square PNG). Without it, a simple mark is shown. |

Staff sign in with a **username**. Supabase needs an e-mail, so the website uses `username@staff.supportservice.app`
behind the scenes (no real mailbox is needed).
