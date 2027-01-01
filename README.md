# buildpack-blood

A [classic Heroku buildpack](https://devcenter.heroku.com/articles/buildpack-api)
for [Blood](https://github.com/anomalyco/blood) apps.

It installs the Blood compiler and Clang/lld, runs `blood build`, and ships
**only the compiled executable** (plus your `Procfile`). The source, the
`.blood` store and the toolchains never reach the slug. Blood programs link
only against libc, which the Heroku stack image provides.

```sh
heroku buildpacks:set https://github.com/jamesward/buildpack-blood
```

## Example

A web app on [`pkg/http`](https://github.com/anomalyco/blood/tree/dev/pkg/http)
that listens on Heroku's `$PORT`. It's
[`test/fixtures/hello-http`](test/fixtures/hello-http), which the tests build
and serve.

`package.blood` (`blood pkg add http` prints the `deps` and `grants` lines):

```blood
Package {
    name: "web"
    version: "0.1.0"
    toolchain: "0.0.30"
    entry: "web.main"
    deps: [
        Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    ]
    grants: [
        Grant { source: .Blood, via: ["http", "schedule"], caps: [.Clock] }
        Grant { source: .Blood, via: ["http", "tls"], caps: [.Fs] }
        Grant { source: .Blood, via: ["http", "tls.io"], caps: [.Fs, .Net] }
    ]
}
```

`main.blood`:

```blood
namespace web

/// Answers `GET /` with a greeting.
priv layer Hello: http.App {
    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        b.add(http.Method.Get, "/", 0)?
    }

    fn handle(mut req: http.Request) -> http.Response {
        if req.route_id() == 0 { http.Response.ok("hello from blood\n") } else { http.Response.status(404) }
    }
}

/// The port to listen on: `PORT` (Heroku sets it), else 8080.
pub fn port_from(value: Option<str>) -> u16 {
    let .Some(s) = value else { return 8080 }
    let n = std.num.parse_u64(s) ?? 8080
    if n > 65535 { 8080 } else { n.to_u16() }
}

pub fn main() needs { std.sys.Env, std.sys.Net, std.sys.Poll, std.sys.Clock } fails { std.sys.IoError, http.RouteConflict } {
    let port = port_from(std.sys.Env.var("PORT"))
    provide { Hello } {
        http.serve_with(port, http.ServeOptions { addr: http.ANY_ADDR }, { _ => .Continue })?
    }
}
```

`Procfile`:

```
web: bin/web
```

Run `blood pkg lock` and commit `package.lock` with the rest, then deploy:

```sh
heroku create --buildpack https://github.com/jamesward/buildpack-blood
git push heroku main
curl https://<app>.herokuapp.com/
```

## Requirements

- A `package.blood` or `workspace.blood` at the repository root (that's what
  `bin/detect` looks for).
- A Heroku stack based on Ubuntu 24.04 or newer (`heroku-24`, `heroku-26`).
  Blood needs Clang 16+, and older stacks don't package it.
- Blood programs target x86-64-v3 CPUs (AVX2, BMI2, FMA). Heroku dynos have
  them: Eco, Basic, Standard-1X/2X and Performance-M/L dynos in the US region
  all reported an Intel Xeon Platinum 8375C (Ice Lake) with every x86-64-v3
  feature when checked in December 2026. Heroku doesn't publish dyno CPU
  models, so if that changes, `heroku config:set BLOOD_CPU=generic` builds for
  older CPUs.

## What the buildpack does

1. **Installs Blood.** The version is `BLOOD_VERSION` if set, else the
   `toolchain: "X.Y.Z"` pin in `workspace.blood` or `package.blood`, else the
   latest release. Pin it so deploys are reproducible:

   ```blood
   Package {
       name: "hello"
       entry: "hello.main"
       toolchain: "0.0.30"
   }
   ```

   The release archive (the `blood` binary with its precompiled `std-store`)
   comes from GitHub releases, is checked against the release's
   `SHA256SUMS.txt`, and is kept in the build cache, so later deploys don't
   download it again.
2. **Installs Clang and lld** from the stack's apt repositories, without root,
   into the build cache (the heroku-community/apt technique, so no Aptfile is
   needed).
3. **Builds.** When there's a `package.lock`, it runs `blood pkg fetch`
   first, because `blood build` doesn't download dependencies. Then it runs
   `blood build [BLOOD_ENTRY] -o bin/<name>`. `blood build`
   makes a release build by default.
4. **Runs `.heroku/build`**, if the app has one: see below.
5. **Replaces the build directory** with the slug:

   ```
   .
   ├── bin/
   │   └── <name>     # the executable
   ├── Procfile       # if your repo has one
   └── ...            # whatever .heroku/build added
   ```

Blood's package and object caches (`~/.cache/blood`) are kept in the build
cache too. An app with dependencies must commit `package.lock` (`blood pkg
lock`); without it `blood build` refuses to build.

## Files beside the executable

An app that needs more than its executable at runtime, such as web assets or a
WebAssembly module it builds, adds an executable `.heroku/build`. It runs after
`blood build`, in the build directory, with Blood and Clang/lld on `PATH`:

| Variable | |
|---|---|
| `BLOOD_SLUG_DIR` | The slug as it will ship: copy what the app needs into it. It already has `bin/<name>`. |
| `BLOOD_APP_CACHE` | A directory kept between deploys, for what takes long to make. |

```sh
#!/bin/sh
set -eu
cp -r web "$BLOOD_SLUG_DIR/web"
```

If it fails, the build fails.

## Procfile

Paths are relative to the slug root. For a package named `hello`:

```
web: bin/hello
```

Without a `Procfile`, the buildpack decides from the executable. Blood
programs link libc dynamically, so one that opens a server socket imports
libc's `listen`:

- It imports `listen`: `bin/release` makes it the `web` process.
- It doesn't: there's no default process, and `bin/compile` warns. Heroku
  stops a `web` dyno that never binds `$PORT`, so add a `Procfile` such as
  `worker: bin/<name>` for programs like that.

## Configuration

| Config var | Effect |
|---|---|
| `BLOOD_VERSION` | Blood version to install (`X.Y.Z` or `latest`). Overrides the manifest pin. |
| `BLOOD_ENTRY` | Entry to build, e.g. `app.main`. Required for a workspace without a root `package.blood`. |
| `BLOOD_BIN_NAME` | Executable name. Default: the part of `BLOOD_ENTRY` before the first `.`, else the package `name`. |
| `BLOOD_BUILD_FLAGS` | Extra `blood build` flags, e.g. `--lto thin`. |
| `BLOOD_CPU` | Passed to Blood; `generic` targets older CPUs. |
| `BLOOD_APT_PACKAGES` | Extra apt packages for the build (space-separated). An `Aptfile` at the repo root works too (package names only). |
| `BLOOD_APT_DEFAULTS` | Replaces the default apt packages (`clang lld`). |
| `BLOOD_TOOLCHAIN_REPO` | GitHub repository with the Blood releases (default `anomalyco/blood`). |
| `BLOOD_SKIP_INSTALL` | Use the `blood` already on `PATH` instead of downloading one. |
| `BLOOD_SKIP_APT` | Skip the Clang/lld install and check; the environment provides them. |

### Workspaces

For a workspace, set the entry to build:

```sh
heroku config:set BLOOD_ENTRY=greeter.main
```

That produces `bin/greeter`. The `Procfile` is read from the repository root.

## Heroku CI

`bin/test-compile` and `bin/test` implement the
[testpack API](https://devcenter.heroku.com/articles/testpack-api).
`bin/test-compile` keeps the source, copies Blood into
`.heroku-blood/toolchain`, puts Clang/lld in `.apt`, writes `.profile.d`
scripts that put them on `PATH` and copy Blood's package cache out of the slug
(Blood refuses one inside the checkout), and runs `blood pkg fetch` when there is a
`package.lock`. `bin/test` runs `blood test` plus any `BLOOD_TEST_ARGS`; its
exit code is the result.

## Development

The tests are bash scripts in `test/`:

| Script | Needs | What it checks |
|---|---|---|
| `test/unit.sh` | nothing | detect, release, server-socket detection, version and pin resolution, the verified download (from a `file://` mirror), apt package lists, config vars |
| `test/smoke-stub.sh` | nothing | compile, release, test-compile and test end to end with a stub Blood release and a stub clang |
| `test/smoke.sh` | `blood` (and clang) on `PATH` | real builds of both fixtures, running the binaries, and `blood test` through the testpack |
| `test/smoke-docker.sh` | docker | the full Heroku path in `heroku/heroku:$STACK-build` (download, apt, build, dependency fetch, cache reuse, testpack), then runs the slugs in `heroku/heroku:$STACK`, including an HTTP request to `hello-http` |

`test/smoke.sh` and `test/smoke-docker.sh` skip when their toolchain is
missing; `REQUIRE_TOOLCHAIN=1` makes that a failure.

### Nix

`blood` isn't in nixpkgs yet, so `flake.nix` takes it from the
[`blood-init` branch](https://github.com/jamesward/nixpkgs/tree/blood-init) of
jamesward/nixpkgs. The dev shell has Blood, shellcheck and the tools the tests
use, and sets `BLOOD_SKIP_INSTALL=1 BLOOD_SKIP_APT=1`, so the buildpack builds
with the Nix Blood (whose wrapper brings Clang and lld):

```sh
nix develop -c ./test/smoke.sh
nix flake check           # shellcheck, unit, smoke-stub and smoke in the sandbox
STACK=24 ./test/smoke-docker.sh
```

To use a local nixpkgs checkout: `--override-input nixpkgs ~/projects/nixpkgs`.

### CI

`.github/workflows/ci.yml` runs shellcheck, the unit and stub tests,
`test/smoke.sh` with Blood from the
[setup-blood action](https://github.com/anomalyco/blood/tree/dev/.github/actions/setup-blood),
and `test/smoke-docker.sh` for heroku-24 and heroku-26.

## Layout

```
bin/
├── detect         # package.blood or workspace.blood at the root
├── compile        # install toolchains, blood build, binary-only slug
├── release        # default web process: the executable, if it listens
├── test-compile   # Heroku CI: toolchains into the slug
├── test           # Heroku CI: blood test
└── util/
    ├── common.sh        # logging, config vars, manifest name, listen check
    ├── toolchain.sh     # sets up Blood + Clang for compile/test-compile
    ├── blood-install.sh # version resolution, verified release install
    └── apt-install.sh   # Clang/lld via apt, without root
test/
├── lib.sh               # shared helpers and stubs
├── unit.sh
├── smoke-stub.sh
├── smoke.sh
├── smoke-heroku.sh      # run inside the build image by smoke-docker.sh
├── smoke-docker.sh
└── fixtures/
    ├── hello-blood/     # a package
    ├── hello-http/      # the pkg/http web app from the example
    └── hello-workspace/ # a workspace with apps/greeter
```

## License

[MIT](LICENSE)
