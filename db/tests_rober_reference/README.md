# Original rober test suite

These 20 SQL files are preserved from the `rober.zip` project so its service-side checks remain available for comparison. They target the older project snapshot and are not included in `db/rebuild_local.ps1`; that runner executes only the current merged tests in `db/tests/`.

Use the current merged test suite for this project. Adapt a reference test before adding it to the runner, since old assumptions about API grants, form availability, or migration names may no longer match the merged system.
