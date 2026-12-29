# Trilium Notes Makefile
# Convenience targets for common development tasks
# Usage: make <target>
#
# The `build` target builds the desktop app from current main.
# Since the fork sync is already complete (main eb5bce79ae includes all 8 branches),
# `make build` builds the fully integrated app.
#
# `make build` delegates to scripts/integrate-build.sh, which fetches
# origin + upstream, merges every unmerged fork branch into an isolated
# temp worktree, then typechecks, packages and installs from that tree
# (and fast-forwards local main when git allows). The main checkout's
# working tree is never disturbed by the merges.
#
# `make install` packages the desktop app and copies it to $(APP_DEST) as
# $(APP_NAME).app, replacing any existing copy (quitting it first if running).
# Defaults: APP_DEST=$(HOME)/Applications, APP_NAME=TriliumDev, so the dev
# build stays distinct from the stable Trilium Notes install. Override either:
#   make install APP_DEST=/Applications
#   make install APP_NAME=TriliumTest

APP_NAME ?= TriliumDev
APP_DEST ?= $(HOME)/Applications

.PHONY: help dev build package install install-app test start-prod start-prod-no-dir flathub-build electron-forge clean

help: ## Show this help message
	@grep -E '^[a-zA-Z_-]+:.*?## .+$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "} {printf "\033[36m%-20s\033[0m %s\n", $$1, $$2}'

dev: ## Launch TriliumDEV in hot-reload watch mode (Vite HMR)
	@pnpm desktop:start

test: ## Run typecheck and plugin Vitest suites
	@pnpm typecheck
	@pnpm --filter client exec vitest run plugins

start-prod: ## Run local production build
	@pnpm desktop:start-prod

start-prod-no-dir: ## Run production build without directory argument
	@pnpm desktop:start-prod-no-dir

flathub-build: ## Build for Flathub packaging
	@pnpm desktop:flathub-build

electron-forge: ## Run electron-forge build step
	@pnpm --filter desktop electron-forge

clean: ## Clean build artifacts
	@rm -rf apps/desktop/dist

build: ## Fetch and integrate every unmerged branch, then build and install APP_NAME.app
	@./scripts/integrate-build.sh build

package: ## Package the desktop app into apps/desktop/dist/out (electron-forge package)
	@pnpm --filter @triliumnext/desktop electron-forge:package

install-app: ## Copy the packaged app to APP_DEST as APP_NAME.app, replacing any existing copy
	@if [ "$$(uname -s)" != "Darwin" ]; then echo "make install-app is macOS-only (the .app bundle)"; exit 1; fi
	@case "$(APP_NAME)" in */*|.*) echo "APP_NAME must be a plain bundle name, got '$(APP_NAME)'"; exit 1;; esac; \
	src=$$(find apps/desktop/dist/out -maxdepth 2 -name '*.app' -type d 2>/dev/null | head -n 1); \
	if [ -z "$$src" ]; then echo "No packaged .app under apps/desktop/dist/out - run 'make install' (or 'make package') first"; exit 1; fi; \
	dest="$(APP_DEST)/$(APP_NAME).app"; \
	staging="$(APP_DEST)/.$(APP_NAME).app.tmp-$$$$"; \
	trap 'rm -rf "$$staging"' EXIT; \
	mkdir -p "$(APP_DEST)" || exit 1; \
	if pgrep -f "$$dest/Contents/MacOS/" >/dev/null 2>&1; then \
		echo "Quitting running $$dest ..."; \
		osascript -e "tell application \"$$dest\" to quit" >/dev/null 2>&1 || true; \
		for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$$dest/Contents/MacOS/" >/dev/null 2>&1 || break; sleep 1; done; \
		pkill -f "$$dest/Contents/MacOS/" 2>/dev/null || true; \
	fi; \
	rm -rf "$$staging"; \
	echo "Installing $$src -> $$dest"; \
	ditto "$$src" "$$staging" || exit 1; \
	if [ -x /usr/libexec/PlistBuddy ]; then \
		/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $(APP_NAME)" "$$staging/Contents/Info.plist" 2>/dev/null \
			|| /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string $(APP_NAME)" "$$staging/Contents/Info.plist" || true; \
		/usr/libexec/PlistBuddy -c "Set :CFBundleName $(APP_NAME)" "$$staging/Contents/Info.plist" 2>/dev/null \
			|| /usr/libexec/PlistBuddy -c "Add :CFBundleName string $(APP_NAME)" "$$staging/Contents/Info.plist" || true; \
	fi; \
	rm -rf "$$dest"; \
	mv "$$staging" "$$dest" || exit 1; \
	trap - EXIT; \
	echo "   Installed $$dest"; \
	echo "   Launch: open \"$$dest\""

install: package install-app ## Package the desktop app and replace APP_NAME.app in APP_DEST

.PHONY: help dev build test start-prod start-prod-no-dir flathub-build electron-forge clean