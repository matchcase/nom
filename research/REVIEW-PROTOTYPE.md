# Review findings — prototype phase, post razor-pass

## Clean

- All 26 suites green (1,062 checks). Zero compilation warnings.
- refine.sls: 21 defines, every export consumed (check-refinements by
  policy.sls, validate-declarations by canonical-tool-schemas, horizon
  by documentation, patterns by census).
- oracle.sls: 6 defines, tested standalone as an available adapter choice.
- No dead code across recently-touched modules.
- Horizons published: refinement-horizon, tool-vocabulary-horizon,
  ledger-verdict-horizon, step-kind-horizon, known-selections-horizon.

## Found during review

1. **PROTOTYPE.md Organ 1 had a duplicated paragraph** — the A8
   recognition text appeared twice (once as original, once added by the
   razor edit). Cosmetic; fixed by using the razor version.

2. **`pricing-snapshot` was defined in gen-spec.py but not in the final
   speculate.ss rewrite** — the bench/speculate.ss file went through six
   revisions and lost track. Resolved by abandoning the file (the
   fence-based wire + pass-at-k.sh covers the same ground).

3. **No other issues found.** The refinement vocabulary, decision-cache
   oracle, fan-out environment, and bench suite are all consistent with
   their test coverage and cross-module imports.
