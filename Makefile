VERSION ?= $(shell grep 'version:' mix.exs | head -1 | sed 's/.*"\([^"]*\)".*/\1/')
SCRIPTS_DIRECTORY ?= $(abspath $(CURDIR)/../scripts)

.PHONY: setup help deps test dialyzer coverage check format clean release publish-release setup-hooks setup-db reset-db logs push-and-publish rpg-theme-cyberpunk rpg-session-start rpg-start-round rpg-next-turn rpg-spectate-help sync-release-version compile


##@ Setup commands
setup: init deps setup-hooks setup-db ## Set up project (deps.get + install git hooks + setup database)
	@echo "✓ Setup complete!"
	@echo ""
	@echo "Next steps:"
	@echo "  1. Configure .env with your database settings (if needed)"
	@echo "  2. Run: make test"
	@echo "  3. Start developing!"
	@echo ""

setup-db: ## Create and migrate test database (required for testing)
	@echo "Setting up test database..."
	@MIX_ENV=test $(MIX) ecto.create || true
	@MIX_ENV=test $(MIX) ecto.migrate
	@echo "✓ Test database created and migrations applied"

reset-db: ## Drop and recreate test database (useful for troubleshooting)
	@echo "⚠️  Resetting test database (dropping and recreating)..."
	@MIX_ENV=test $(MIX) ecto.drop || true
	@MIX_ENV=test $(MIX) ecto.create
	@MIX_ENV=test $(MIX) ecto.migrate
	@echo "✓ Test database reset complete"

init:
	@if [ ! -d .git ]; then git init; echo "Git initialized."; else echo "Git already initialized."; fi

_compile-impl:
	@LOG_FILE="/tmp/compile-rpg-$$(date +%s).log"; \
	echo "Compiling rpg and logging to $$LOG_FILE..."; \
	set -o pipefail; \
	$(MIX) compile 2>&1 | tee "$$LOG_FILE"; \
	rc=$$?; \
	echo "✓ Compilation log: $$LOG_FILE"; \
	exit $$rc

deps:
	$(MIX) deps.get

##@ Development commands
test: ## Run all tests
	$(MIX) test

dialyzer: deps ## Run static analysis
	$(MIX) dialyzer

coverage: ## Run tests with coverage
	$(MIX) coveralls

check: test credo ## Run all checks (test, credo, dialyzer)
	@echo "All checks passed!"

format: ## Format Elixir code
	$(MIX) format

clean: ## Clean build artifacts
	$(MIX) clean
	rm -rf _build cover

##@ Release commands
release: ## Build OTP release locally
	@echo "==============================================="
	@echo "Building OTP release"
	@echo "==============================================="
	MIX_ENV=prod $(MIX) release
	@echo ""
	@echo "✓ Release built successfully"
	@echo "Location: _build/prod/rel/rpg_bot/"
	@echo ""

publish-release: release ## Build, package, and publish to GitHub
	@echo "==============================================="
	@echo "Publishing release to GitHub"
	@echo "==============================================="
	@echo ""
	@echo "Version: $(VERSION)"
	@echo "Creating release tarball..."
	@tar -czf rpg_bot-$(VERSION).tar.gz -C _build/prod/rel rpg_bot/
	@echo "✓ Tarball created: rpg_bot-$(VERSION).tar.gz"
	@echo ""
	@echo "Creating GitHub release v$(VERSION)..."
	@if gh release view v$(VERSION) >/dev/null 2>&1; then \
		gh release upload v$(VERSION) rpg_bot-$(VERSION).tar.gz --clobber; \
	else \
		gh release create v$(VERSION) rpg_bot-$(VERSION).tar.gz \
			--title "Release v$(VERSION)" \
			--notes "RPG Bot Elixir release v$(VERSION)." \
			--draft=false; \
	fi
	@echo "✓ Release published to GitHub"
	@echo ""
	@echo "Syncing release marker..."
	@$(MAKE) sync-release-version
	@echo ""
	@$(MAKE) publish-deploy-event TARGET=mini
	@echo ""

##@ Normal workflow
push-and-publish: git-push publish-release ## Push then publish release asset

sync-release-version:
	@VERSION=$$(sed -n 's/^[[:space:]]*version:[[:space:]]*"\([^"]*\)".*/\1/p' mix.exs | head -n 1); \
	if [ -z "$$VERSION" ]; then \
		echo "❌ Failed to resolve version from mix.exs"; exit 1; \
	fi; \
	TIMESTAMP=$$(date -u +"%Y-%m-%dT%H:%M:%SZ"); \
	echo "$$VERSION" > .release-published; \
	echo "✅ Synced release version: v$$VERSION ($$TIMESTAMP)"

# --- RPG game control targets ---
NATS_SERVER := nats://localhost:4222

##@ RPG game control
rpg-theme-cyberpunk: ## Set cyberpunk theme with rules
	@nats request --server $(NATS_SERVER) rpg.theme.change '{"setting":"cyberpunk","tone":"gritty","mechanic":"hacking","rules":{"dice_notation":"1d20","action_types":["attack","hack","evade","buff","inspect","inspire"],"initiative_method":"roll"},"tenant_id":"00000000-0000-0000-0000-000000000001"}' --timeout 5s

rpg-session-start: ## Start session with bot players
	@nats request --server $(NATS_SERVER) rpg.session.start '{"bot_ids":["gtd_bot","synapse","llm_bot"],"scene_description":"Neon-drenched alleyway. Three figures circle each other under a flickering hologram ad.","tenant_id":"00000000-0000-0000-0000-000000000001"}' --timeout 5s

rpg-mission-start:
	@nats request --server $(NATS_SERVER) rpg.mission.start '{"rounds":$(or $(ROUNDS),5),"tenant_id":"00000000-0000-0000-0000-000000000001"}' --timeout 60s

rpg-mission-stop:
	@if [ -z "$(SESSION_ID)" ]; then \
	  echo "Error: SESSION_ID not set. Usage: make rpg-mission-stop SESSION_ID=e291bf79-..."; \
	  exit 1; \
	fi
	@nats request --server $(NATS_SERVER) rpg.mission.stop '{"session_id":"$(SESSION_ID)","tenant_id":"00000000-0000-0000-0000-000000000001"}' --timeout 5s

rpg-start-round: ## SESSION_ID=... - Begin a round
	@if [ -z "$(SESSION_ID)" ]; then \
	  echo "Error: SESSION_ID not set. Usage: make rpg-start-round SESSION_ID=e291bf79-..."; \
	  exit 1; \
	fi
	@nats request --server $(NATS_SERVER) rpg.turn.start_round '{"session_id":"$(SESSION_ID)","tenant_id":"00000000-0000-0000-0000-000000000001"}' --timeout 5s

rpg-next-turn: ## SESSION_ID=...   - Advance turn (bot autoplay)
	@if [ -z "$(SESSION_ID)" ]; then \
	  echo "Error: SESSION_ID not set. Usage: make rpg-next-turn SESSION_ID=e291bf79-..."; \
	  exit 1; \
	fi
	@nats request --server $(NATS_SERVER) rpg.turn.next '{"session_id":"$(SESSION_ID)","tenant_id":"00000000-0000-0000-0000-000000000001"}' --timeout 5s

rpg-spectate-help: ## Show spectate controls
	@echo "RPG Spectate — Hearth TUI controls"
	@echo ""
	@echo "  Tab (x2)      - Switch to spectate panel"
	@echo "  n             - Advance to next turn (calls rpg.turn.next)"
	@echo "  N             - Start a new round (calls rpg.turn.start_round)"
	@echo "  q / Ctrl+C    - Quit"
	@echo ""
	@echo "Quick start:"
	@echo "  1. make rpg-theme-cyberpunk"
	@echo "  2. make rpg-session-start"
	@echo "  3. make rpg-start-round SESSION_ID=<id-from-step-2>"
	@echo "  4. Open hearth TUI, Tab to spectate, press n to watch bots play"

##@ Operations (deployed server logs)
logs: ## Tail server log with grc (auto-detected by repo name; make -C .. install-grc)
	@$(SCRIPTS_DIRECTORY)/tail_bot_log.sh

# Shared targets (push, credo, pre-push-cleanup, bump-version, git-push).
# Defined once in bot_army_infra so they cannot drift per repo.
BOT_ARMY_COMMON_MK := $(abspath $(CURDIR)/../bot_army_infra/make/common.mk)
ifeq ($(wildcard $(BOT_ARMY_COMMON_MK)),)
$(warning bot_army_infra not found at $(BOT_ARMY_COMMON_MK) - shared targets unavailable)
else
include $(BOT_ARMY_COMMON_MK)
endif
HELP_TITLE := RPG Bot
