#!/usr/bin/env bash
# Fail with a clear message when a required tool is missing or too old.
set -euo pipefail

fail() {
  echo "Missing prerequisite: $1" >&2
  exit 1
}

command -v Rscript >/dev/null || fail "R 4.4 (https://cran.r-project.org)"
command -v node >/dev/null || fail "Node.js 24 LTS (https://nodejs.org)"
command -v age >/dev/null || fail "age, for encrypted backups (https://age-encryption.org)"
command -v npm >/dev/null || fail "npm, which is included with Node.js"

r_version=$(Rscript --vanilla -e 'cat(format(getRversion()))')
[[ $r_version == 4.4.* ]] || fail "R 4.4, which renv.lock is built for (found $r_version)"

node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 24 ? 0 : 1)' ||
  fail "Node.js 24 or newer (found $(node --version))"

echo "R $r_version, Node.js $(node --version), npm $(npm --version)"
