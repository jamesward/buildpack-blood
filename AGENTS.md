# AGENTS.md: buildpack-blood

Classic Heroku buildpack (bash) for Blood apps: installs Blood and Clang/lld, runs `blood build`, and ships only the executable (plus the Procfile) as the slug. Modeled on `buildpack-scala-native`.

## Skills

Follow the `zen-of-projects` Skill (its "Heroku Buildpack Projects" section); this file records only project facts and exceptions. For design and testing strategy, follow `zen-of-james`. They come from the `skills` MCP server (in `.mcp.json` and `.kiro/settings/mcp.json`). Read the relevant ones before working.

## MCP

`skills` (the Skills) and `javadocs`, which the factory sync adds to every buildpack. In Claude Code their tools are deferred: load them with ToolSearch.

## Build & test

```bash
shellcheck -x --severity=warning bin/detect bin/compile bin/release bin/test bin/test-compile bin/util/*.sh test/*.sh
./test/unit.sh && ./test/smoke-stub.sh
nix develop -c ./test/smoke.sh      # real builds with the Nix blood
STACK=24 ./test/smoke-docker.sh     # full Heroku path in heroku/heroku:24-build
nix flake check                     # shellcheck, unit, smoke-stub, smoke
```

CI (`.github/workflows/ci.yml`) runs shellcheck, unit, smoke-stub, smoke (Blood from `anomalyco/blood/.github/actions/setup-blood`) and smoke-docker for heroku-24 and heroku-26.

## Facts

- Blood isn't in nixpkgs yet; the flake uses `github:jamesward/nixpkgs/blood-init`. The Nix wrapper sets `BLOOD_CC` and adds clang/lld to PATH only inside blood, so the dev shell sets `BLOOD_SKIP_APT=1` (which also skips the clang check).
- The fixtures pin `toolchain: "0.0.19"`; the setup-blood action in CI installs the version they pin.
- `blood` honors a manifest `toolchain:` pin by auto-installing that version into `~/.blood`; the buildpack sets `BLOOD_TOOLCHAIN_AUTO=0` (and `BLOOD_TOOLCHAIN=local` when `BLOOD_VERSION` overrides the pin) so it never does.
- The release `std-store` has read-only directories; remove it with `chmod -R u+w` first.

## Production

`jamesward/rss2mcp` builds with this buildpack on Heroku, so every push to `main` is what it builds with on its next deploy. Changes under `bin/` need a human (`needs-human`); CI, test, fixture and doc changes follow the normal merge policy.

## Maintenance routine

`.factory/MAINTENANCE.md`, run by a scheduled routine.
