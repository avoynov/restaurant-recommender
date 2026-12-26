# eval/

Code that builds and runs the evaluation, and the written guidelines labellers follow. The plan is the
[eval plan](https://claude.ai/artifact/BaiPny9U2FEeMsDe5jyEk7).

**No eval data lives here.** The repo is public, so test sets, cases, labels, grades and run results
live only in the private `eval` schema in Supabase, which the API does not expose. Actions logs print
counts and scores only. `scripts/check-no-data.js` blocks `eval/sets/`, `eval/labels/`,
`eval/grades/`, `eval/results/` and similar folders.

Planned contents (phase 1, steps 8 to 12):

| Path | What it is |
|---|---|
| `guides/dossier.md` | What counts as right for each kind of facet, when a value should be unknown, how to judge an aspect |
| `draw/` | The fixed, stratified draw of the first 100 places into D15, D50 and the rest |
| `runners/` | R20 and T30 rebuilds, the effort and model check, the gate report |
| `stats/` | Krippendorff's alpha, paired bootstrap intervals |
