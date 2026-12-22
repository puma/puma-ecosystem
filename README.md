# puma-ecosystem

Ecosystem integration test suite for [Puma](https://github.com/puma/puma), modeled on `vite-ecosystem-ci` and Rust's Crater (see [puma/puma#4352](https://github.com/puma/puma/issues/4352)).

Runs real open-source Ruby/Rack/Rails server and system test suites—plus targeted integration fixtures—against arbitrary Puma refs (branches, tags, commit SHAs, or `HEAD`).

## Targets

Defined in [`apps.yml`](apps.yml):

| Target | What it tests |
| --- | --- |
| `thruster` | `basecamp/thruster` HTTP proxy in front of real Puma (framing, keep-alive, streaming, gzip, `X-Sendfile`, headers) |
| `capybara` | `teamcapybara/capybara` Puma server specs |
| `turbo-rails` | `hotwired/turbo-rails` system tests exercising Turbo Streams & ActionCable over Puma |
| `sinatra` | `sinatra/sinatra` real-TCP integration tests (streaming, chunking, headers) against Puma |
| `rackup` | `rack/rackup` test suite + live `rackup -s puma` boot & HTTP smoke test |
| `solid-queue` | Minimal Rails app with 2 Puma workers + `solid_queue` plugin in fork mode: job execution + clean `pumactl stop` shutdown |
| `lobsters` | `lobsters/lobsters` feature specs + live `bin/puma` boot & HTTP smoke checks |
| `rails` | `rails/rails` Puma-exercising sub-suites (`actioncable`, `actionpack/test/dispatch/system_testing`, `railties/test/commands`) |
| `once-campfire` | `basecamp/once-campfire` Rails system tests (`test:system`) over headless Chrome + Puma |
| `fizzy` | `basecamp/fizzy` Rails system tests (`test:system`, SQLite mode) over headless Chrome + Puma |
| `mastodon` | `mastodon/mastodon` JavaScript system specs over Playwright Chromium + Puma, excluding standalone Node streaming specs |
| `danbooru` | `danbooru/danbooru` Puma boot/cluster/limits tests and Playwright Chromium system tests |

## How It Works

1. **`apps.yml`** pins each external repository to a known-green commit SHA (no Git submodules).
2. **`bin/run-app`** compiles Puma's C extension (`ext/puma_http11`) for the active Ruby, generates a temporary `Gemfile.puma_ci` that overrides only `puma` with `path: ENV["PUMA_PATH"]`, and executes the target's test command.
3. **`.github/workflows/ecosystem.yml`** runs:
   - **Weekly** on Mondays at 06:00 UTC against `puma/puma@main`.
   - **On demand** via `workflow_dispatch` with:
     - `puma_ref`: branch, release tag (e.g. `v8.2.0`), commit SHA, or `HEAD`
     - `baseline_ref`: optional baseline ref (e.g. `main` or `v8.2.0`) for Crater A/B comparison — if a target fails on `puma_ref`, it is automatically re-run against `baseline_ref` to distinguish a **regression** from a **pre-existing** failure
     - `apps`: optional comma-separated subset of targets

## Running Locally

```bash
# List available targets
bin/run-app --list

# Run a single target against puma/puma@main (clones into .work/)
bin/run-app thruster --puma-ref main

# Run against a release tag or local checkout
bin/run-app solid-queue --puma-ref v8.2.0
bin/run-app rackup --puma-path ../puma
```

## Triggering via GitHub CLI

```bash
# Test a release tag against main as baseline
gh workflow run ecosystem.yml -f puma_ref=v8.2.0 -f baseline_ref=main

# Test a specific branch on a subset of targets
gh workflow run ecosystem.yml -f puma_ref=my-branch -f baseline_ref=main -f apps=thruster,solid-queue
```
