# Install bundles

`1_centre_baseline.sql`, `2_centre_admin.sql`, and `3_merge.sql` are generated bundles for a new project. The third bundle is built from every file in `supabase/migrations/`; its source migration count changes as the project grows. `python tools/build_install.py` regenerates these bundles from this repository.

These bundles are not a substitute for reviewing the target project. They have not been run against a hosted database from this workspace. Before applying any SQL, verify the database is the intended one, review current schema and data, and make a backup. Do not run the fresh-project bundles on an existing merged database.

For an existing database, review and apply the needed migrations from `supabase/migrations/` in filename order. The latest local change is `20261230000300_merge_112_person_delete.sql`.

The baseline bundle is derived from the centre baseline files and includes its sample data. The admin bundle has the account setup block that must be edited before use. The merge bundle includes the numbered migration files. The old separate `4_public_site_counsellors.sql` and `5_public_prices.sql` files are historical supplements; use the migration folder as the current source of truth.

`build_install.py` does not connect to Supabase or run SQL. It only concatenates source files into local install bundles. `2_centre_admin.sql` also needs the `04-beneficiary-links` files, which are not in this repository: when they are absent the script says which ones are missing and leaves the committed bundle untouched instead of writing it without them.
