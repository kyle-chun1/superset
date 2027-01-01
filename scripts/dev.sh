#!/usr/bin/env bash
# Run the API and the frontend together. Ctrl-C, or either one exiting, stops
# both.
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -d frontend/node_modules ]] || {
  echo "Dependencies are not installed. Run: make setup" >&2
  exit 1
}

pids=()
stop() {
  trap - EXIT INT TERM
  kill "${pids[@]}" 2>/dev/null || true
  wait
}
trap stop EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

(cd backend && exec Rscript plumber.R) &
pids+=($!)
(cd frontend && exec node_modules/.bin/vite) &
pids+=($!)

echo "To open and sign in, run in another terminal: make open"

# macOS ships bash 3.2, which has no "wait -n".
while kill -0 "${pids[0]}" 2>/dev/null && kill -0 "${pids[1]}" 2>/dev/null; do
  sleep 1
done
echo "A development server stopped, so both are being shut down." >&2
exit 1
