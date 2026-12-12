SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

DC := docker compose --env-file .env -f docker-compose.yml
RUN_ID ?=

.PHONY: help bootstrap up wait seed db-install db-reinstall pipeline incremental dashboard verify test lint logs ps down clean

help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"; printf "\nNEXUS - Enterprise Data Integration & Automation Platform\n\nUsage: make <target>\n\n"} /^[a-zA-Z_-]+:.*##/ {printf "  %-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@printf "\nFirst run: make bootstrap && edit .env && make pipeline\n\n"

bootstrap: ## Create .env from the example and runtime directories
	@if [ ! -f .env ]; then cp .env.example .env; echo "created .env (change the passwords before exposing anything)"; fi
	@mkdir -p logs data/archive data/landing data/.rendered data/pos
	@chmod +x scripts/*.sh 2>/dev/null || true

up: bootstrap ## Start Oracle, MySQL and PostgreSQL
	$(DC) up -d
	@echo "containers started; run 'make wait' (Oracle first start can take several minutes)"

wait: bootstrap ## Wait for all database healthchecks
	scripts/wait_for_dbs.sh

seed: bootstrap ## Reload the generated CRM/ERP source data (destructive on sources)
	scripts/load_seed.sh

db-install: bootstrap ## Install/validate Oracle schemas, packages and seed dimensions
	scripts/setup_db.sh

db-reinstall: bootstrap ## Drop Oracle volumes and reinstall everything (destructive)
	$(DC) down -v
	$(MAKE) up
	scripts/wait_for_dbs.sh
	scripts/setup_db.sh --force

pipeline: bootstrap ## Full load: start DBs, install Oracle objects, run the pipeline
	$(MAKE) up
	scripts/wait_for_dbs.sh
	scripts/setup_db.sh
	scripts/orchestrate.sh --mode full --triggered-by make-pipeline

incremental: bootstrap ## Apply demo source changes + today's POS and run incrementally
	$(MAKE) up
	scripts/wait_for_dbs.sh
	scripts/setup_db.sh
	scripts/demo_incremental.sh

dashboard: bootstrap ## Build and start the read-only operations dashboard
	$(MAKE) up
	$(MAKE) wait
	$(MAKE) db-install
	$(DC) up -d --build dashboard
	@echo "dashboard: http://localhost:$${DASHBOARD_PORT:-8090}"

verify: bootstrap ## Re-run reconciliation for RUN_ID (default: latest)
	scripts/verify.sh $(RUN_ID)

test: lint ## Run static checks and dashboard unit tests
	@if [ -f dashboard/package-lock.json ]; then \
		cd dashboard && npm ci --no-audit --no-fund && npm test; \
	else \
		echo "dashboard/package-lock.json missing; run 'cd dashboard && npm install'"; exit 1; \
	fi

lint: bootstrap ## Bash syntax, Python compile and compose validation
	scripts/check.sh

logs: ## Follow logs from every service
	$(DC) logs -f --tail=100

ps: ## Show container state
	$(DC) ps

down: ## Stop the stack, keep volumes
	$(DC) down

clean: ## Stop the stack and delete database volumes (destructive)
	$(DC) down -v
