.PHONY: test test-backbone test-tui test-package release-smoke smoke \
	lint indent indent-check build build-nom build-tui package package-nom clean

# The CI-side parens and accessor ratchet. `test-lint.sh` pins the linter's
# own refusals (each case must fail for the reason it names); the second
# command lints the tree.
lint:
	./scripts/test-lint.sh
	chez --program scripts/lint-scheme.ss

# The ignition switch: every organ, offline, scripted, under a minute.
# Run before any commit; `make test-backbone` remains the full suite. Lint
# and indentation run first so a bracket error or a formatting drift is
# reported before anything compiles.
smoke: lint indent-check
	set -eu; d=$$(mktemp -d); \
	  trap 'rm -rf "$$d"' EXIT HUP INT TERM; \
	  chez --libdirs scheme --program scheme/smoke.ss "$$d/smoke"; \
	  chez --libdirs scheme --program scheme/oracle-registry-tests.ss \
	    "$$d/registry"; \
	  chez --libdirs scheme --program scheme/human-oracle-tests.ss \
	    "$$d/human"; \
	  chez --libdirs scheme --program scheme/fold-tool-tests.ss; \
	  chez --libdirs scheme --program scheme/cli-vocabulary-tests.ss

test: lint indent-check test-backbone test-tui test-package

test-backbone:
	chez --libdirs scheme --program scheme/base-tests.ss
	chez --libdirs scheme --program scheme/json-tests.ss
	chez --libdirs scheme --program scheme/domain-tests.ss
	chez --libdirs scheme --program scheme/context-tests.ss
	chez --libdirs scheme --program scheme/policy-tests.ss
	chez --libdirs scheme --program scheme/refine-tests.ss
	chez --libdirs scheme --program scheme/oracle-tests.ss
	set -eu; reg_dir=$$(mktemp -d); \
	  trap 'rm -rf "$$reg_dir"' EXIT HUP INT TERM; \
	  chez --libdirs scheme --program scheme/oracle-registry-tests.ss \
	    "$$reg_dir/oracle-registry"; \
	  chez --libdirs scheme --program scheme/human-oracle-tests.ss \
	    "$$reg_dir/human-oracle"; \
	chez --libdirs scheme --program scheme/vocabulary-tests.ss
	chez --libdirs scheme --program scheme/cli-vocabulary-tests.ss
	chez --libdirs scheme --program scheme/reducer-tests.ss
	set -eu; test_dir=$$(mktemp -d); \
	  test -n "$$test_dir"; \
	  trap 'rm -rf "$$test_dir"' EXIT HUP INT TERM; \
	  chez --libdirs scheme --program scheme/sqlite-tests.ss "$$test_dir/sqlite.db"; \
	  chez --libdirs scheme --program scheme/retrieve-tests.ss "$$test_dir/retrieve.db"; \
	  chez --libdirs scheme --program scheme/capacity-tests.ss "$$test_dir/capacity.db"; \
	  chez --libdirs scheme --program scheme/trajectory-tests.ss \
	    "$$test_dir/trajectory.db" "$$test_dir/trajectory-workspace"; \
	  chez --libdirs scheme --program scheme/ledger-tests.ss \
	    "$$test_dir/ledger.db" "$$test_dir/ledger-workspace"; \
	  chez --libdirs scheme --program scheme/store-tests.ss "$$test_dir/store.db"; \
	  chez --libdirs scheme --program scheme/scaling-tests.ss \
	    "$$test_dir/scaling.db"; \
	  chez --libdirs scheme --program scheme/platform-tests.ss "$$test_dir/platform"; \
	  chez --libdirs scheme --program scheme/tools-tests.ss \
	    "$$test_dir/tools.db" "$$test_dir/tools-workspace"; \
	  chez --libdirs scheme --program scheme/runtime-tests.ss \
	    "$$test_dir/runtime.db" "$$test_dir/runtime-workspace"; \
	  chez --libdirs scheme --program scheme/cancellation-tests.ss \
	    "$$test_dir/cancellation.db" "$$test_dir/cancellation-workspace"; \
	  chez --libdirs scheme --program scheme/provider-http-tests.ss \
	    "$$test_dir/provider-http" \
	    "$$(pwd)/scheme/fixtures/http-server.rb"; \
	  chez --libdirs scheme --program scheme/provider-conformance-tests.ss \
	    "$$test_dir/provider-conformance"; \
	  chez --libdirs scheme --program scheme/provider-cache-tests.ss \
	    "$$test_dir/provider-cache"; \
  mkdir "$$test_dir/architecture"; \
  chez --libdirs scheme --program scheme/architecture-tests.ss \
    "$$test_dir/architecture"; \
  mkdir "$$test_dir/accumulate"; \
  chez --libdirs scheme --program scheme/accumulate-tests.ss \
    "$$test_dir/accumulate"; \
	  ./scripts/test-cli.sh

test-tui:
	cargo test
	cargo clippy --all-targets -- -D warnings

test-package: package-nom
	@set -eu; \
	  for needle in "$${CARGO_HOME:-$$HOME/.cargo}/registry/src/" "$$(pwd)"; do \
	    rc=0; \
	    rg -aFq "$$needle" dist/nom || rc=$$?; \
	    if [ "$$rc" -eq 0 ]; then \
	      echo "FAIL packaged bundle contains local path: $$needle" >&2; \
	      exit 1; \
	    elif [ "$$rc" -ne 1 ]; then \
	      echo "FAIL path-leak scan errored (exit $$rc)" >&2; \
	      exit 1; \
	    fi; \
	  done
	NOM_PACKAGED_CLI="$$(pwd)/dist/nom/nom" ./scripts/test-cli.sh
	# Timing-based, so it runs against the packaged binary: the source CLI
	# spends over a second loading libraries per invocation, which stretches
	# the same sweep from ten seconds to a minute and a half.
	NOM_PACKAGED_CLI="$$(pwd)/dist/nom/nom" ./scripts/test-durability.sh
	./scripts/test-tui.sh "$$(pwd)/dist/nom"
	touch dist/nom/libexec/obsolete.so
	if ./scripts/package-nom.sh >/dev/null 2>&1; then \
	  echo "FAIL package accepted an unknown stale file" >&2; \
	  exit 1; \
	fi
	rm dist/nom/libexec/obsolete.so
	./scripts/package-nom.sh

release-smoke: package-nom
	./scripts/release-smoke.sh "$$(pwd)/dist/nom"

# Emacs scheme-mode is the formatter. The tree was normalised in one
# deliberate commit (c2ac8be); `make indent' rewrites files, and
# `indent-check' verifies without writing and is part of smoke and test.
# CI installs emacs-nox for the backbone job, which runs smoke.
indent:
	@command -v emacs >/dev/null 2>&1 || { \
	  echo "make indent needs emacs" >&2; exit 1; }
	set -eu; \
	  files="$$(find scheme -name '*.sls' -o -name '*.ss' | sort)"; \
	  for f in $$files scripts/lint-scheme.ss; do \
	    emacs -Q --batch "$$f" \
	      --eval "(progn (require 'scheme) (put 'guard 'scheme-indent-function 1) (scheme-mode) (setq indent-tabs-mode nil) (indent-region (point-min) (point-max)) (save-buffer))" \
	      >/dev/null; \
	  done

indent-check:
	@command -v emacs >/dev/null 2>&1 || { \
	  echo "make indent-check needs emacs" >&2; exit 1; }
	set -eu; \
	  files="$$(find scheme -name '*.sls' -o -name '*.ss' | sort)"; \
	  emacs -Q --batch -l scripts/check-indent.el -- \
	    $$files scripts/lint-scheme.ss

build: build-nom build-tui

build-nom: build/chez/nom.so

build/chez/nom.so: $(wildcard scheme/nom/*.sls) scheme/matchable.sls scheme/nom-cli.ss scheme/build-nom.ss
	mkdir -p build/chez/lib/nom
	chez --script scheme/build-nom.ss

target/release/nom-tui: build-tui

# Let Cargo check freshness, including flags, even after a direct cargo build.
# Panic locations in dependencies can otherwise expose the builder's home.
# Cargo's unit separator keeps paths containing spaces in a single argument.
build-tui:
	@set -eu; \
	  sep=$$(printf '\037'); \
	  flags=$${CARGO_ENCODED_RUSTFLAGS-$$(printf '%s' "$${RUSTFLAGS-}" | tr ' ' '\037')}; \
	  flags="$${flags:+$$flags$$sep}--remap-path-prefix=$${CARGO_HOME:-$$HOME/.cargo}=cargo"; \
	  export CARGO_ENCODED_RUSTFLAGS="$$flags$${sep}--remap-path-prefix=$$PWD=."; \
	  cargo build --release

package: package-nom

package-nom: build-nom build-tui
	./scripts/package-nom.sh

clean:
	rm -rf build dist target
