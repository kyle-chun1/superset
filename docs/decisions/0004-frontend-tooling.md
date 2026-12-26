# 4. Frontend tooling choices

**Status:** Accepted in M1.1

**Decision.**

- Browser tests are in `frontend/e2e`, not the proposed `tests/e2e`, so they resolve
  packages from `frontend/` and no second `package.json` is needed.
- TypeScript 5.9, ESLint 9, jsdom 27.0 and Vitest 4 are used instead of the newest major
  versions. Those either exclude the installed Node.js 23 or are not supported yet by
  typescript-eslint and openapi-typescript.
- React Router provides navigation.
- `openapi-typescript` generates API types, and a small validator checks the contract.
- A Makefile runs the commands of both halves.

**Consequences.** `npm audit` is clean. ESLint 9 no longer receives updates, so move to
Node.js 24 and ESLint 10 once the accessibility plugin supports it.
