# Development commands. Run "make" to list them.
.DEFAULT_GOAL := help
.PHONY: help prereqs setup db-init backend frontend dev open test test-backend \
	test-backend-slow test-backend-other test-decoder test-frontend test-e2e typecheck lint lint-backend lint-decoder lint-frontend contract measurements build audit check screenshots

help: ## List commands
	@awk -F ':.*## ' '/^[a-z0-9-]+:.*## /{printf "  %-15s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

prereqs: ## Check that R, Node.js and npm are installed
	@./scripts/check-prereqs.sh

setup: prereqs ## Restore all pinned dependencies and the test browser
	cd backend && Rscript -e 'renv::restore(prompt = FALSE)'
	cd backend/decoder && npm ci --ignore-scripts
	cd frontend && npm ci && npx playwright install chromium

db-init: ## Create or upgrade the local database
	cd backend && Rscript plumber.R --init-db

backend: ## Start the API
	cd backend && Rscript plumber.R

frontend: ## Start the frontend development server
	cd frontend && npm run dev

dev: prereqs ## Start the API and the frontend together
	@./scripts/dev.sh

open: ## Sign in to the running application with the default browser
	@cd backend && Rscript plumber.R --open

test: test-backend test-decoder test-frontend test-e2e ## Run every test suite

test-backend: ## Run the R tests
	cd backend && Rscript tests/testthat.R

# Together the same as test-backend. CI runs them at the same time.
test-backend-slow test-backend-other:
	cd backend && Rscript tests/testthat.R $(@:test-backend-%=%)

test-decoder: ## Run the tests of the activity file decoder
	cd backend/decoder && node --test 'tests/*.test.mjs'

test-frontend: ## Run the frontend unit and component tests
	cd frontend && npm test

test-e2e: ## Run the browser tests against a real, temporary backend
	cd frontend && npm run test:e2e

typecheck: ## Check TypeScript types
	cd frontend && npm run typecheck

lint: lint-backend lint-decoder lint-frontend ## Lint R, JavaScript and TypeScript

lint-backend: ## Lint R
	cd backend && Rscript tests/lint.R

# Uses the frontend's copy and rules, so that the decoder needs no tools of its own.
lint-decoder: ## Lint the activity file decoder
	cd backend/decoder && ../../frontend/node_modules/.bin/eslint \
		--config ../../frontend/eslint.config.js --max-warnings 0 .

lint-frontend: ## Lint TypeScript
	cd frontend && npm run lint

contract: ## Validate the OpenAPI document and the types generated from it
	cd frontend && npm run api:lint && npm run api:check

measurements: ## Generate docs/database/measurements.md from the dictionary
	cd backend && Rscript tests/measurements.R

build: ## Build the frontend for production
	cd frontend && npm run build

audit: ## Check npm packages for known vulnerabilities
	cd frontend && npm audit
	cd backend/decoder && npm audit

check: lint typecheck contract test build audit ## Run everything CI runs, except secret scanning

screenshots: ## Capture synthetic-data screenshots into screenshots/
	cd frontend && SUPERSET_SCREENSHOTS="$(CURDIR)/screenshots" \
		npx playwright test --project=screenshots
