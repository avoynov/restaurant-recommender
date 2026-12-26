# requests/

The Pages app saves one JSON file here per request; that push starts the
"Ingest and publish" workflow. Results and status go to the `data` branch.
See ../jobs/ingest/src/worker.js for the request formats. This folder goes away in phase 1 step 3, when sharing moves to Supabase.
