# rust-build-ci-example

A small Rust workspace that exists to prove the org's release setup for Rust command-line tools. The setup itself
lives in [A2-ai/release-workflows](https://github.com/A2-ai/release-workflows), as the reusable workflow
[`rust-release.yml`](https://github.com/A2-ai/release-workflows/blob/main/.github/workflows/rust-release.yml); its
[documentation](https://github.com/A2-ai/release-workflows/blob/main/rust/README.md) has the targets and why, every
input, the checks, and what they do and do not establish. This repository calls it exactly as a real tool such as
[rv](https://github.com/A2-ai/rv), [pharos](https://github.com/A2-ai/pharos) or
[dvs2](https://github.com/A2-ai/dvs2) would, and is its integration test.

The code builds in seconds but carries the dependencies that make release builds hard: [ring](https://crates.io/crates/ring)
(through rustls) and [blake3](https://crates.io/crates/blake3) compile C and assembly, and there are two binaries in one
workspace, each with the commit in `--version`.

## What is here

- [`.github/workflows/release.yml`](.github/workflows/release.yml): releases `ci-example` on tags `vX.Y.Z`. It names
  the binary, the package whose version names the release, the six targets and `version-check: name-version-commit`,
  and pins the shared workflow to a commit. A manual run can choose the targets.
- [`.github/workflows/release-ci-example-server.yml`](.github/workflows/release-ci-example-server.yml): releases
  `ci-example-server` on its own version, on tags `ci-example-server-vX.Y.Z` (`tag-prefix`), as releases that are not
  marked latest (`make-latest: false`). This is the pattern for a repository that ships two tools versioned
  separately; see [Several tools in one repository](https://github.com/A2-ai/release-workflows/blob/main/rust/README.md#several-tools-in-one-repository).
- [`.github/release/smoke/`](.github/release/smoke): one smoke script per binary. The shared workflow runs each on
  the build machine for every target, and again in the clean Linux images. Each checks `--version` is
  `NAME VERSION (COMMIT)` and runs `self-test`.
- `self-test`, a subcommand of both binaries, exercises each native dependency. Most checks compare against answers
  from outside the library: published SHA-256, AES-256-GCM and short-input BLAKE3 vectors, a tampered message that
  must be refused, and gzip and zip files packed by the system's own tools. Some do not: the 1 MiB BLAKE3 check
  compares the library with itself, the TLS check builds a client configuration but makes no connection, and the
  gzip and zip round trips decode the library's own output. The checks run one at a time, on one CPU and without
  network, so they reach only that CPU's assembly paths. A real tool's smoke script would run real commands on
  fixtures instead.
- [`.github/workflows/ci.yml`](.github/workflows/ci.yml): formatting, clippy, tests and `self-test` on Linux x86_64,
  Linux arm64 and macOS, on every push to `main` and every pull request.
- [`.github/dependabot.yml`](.github/dependabot.yml): moves the pinned actions, the pin of the shared workflow, and
  the Cargo lockfile.

## Releasing

Each binary has its own version: `ci-example` takes the workspace version, `ci-example-server` sets its own in
`crates/ci-example-server/Cargo.toml`. Push `vX.Y.Z` (the `ci-example` version) to release `ci-example`, or
`ci-example-server-vX.Y.Z` (the server's version) to release the server. Each release holds one archive per target,
`NAME-vVERSION-TARGET.tar.gz` (a `.zip` on Windows), plus `checksums.txt`. Releases up to v0.4.1 held both binaries. A manual run (Actions, Release, "Run
workflow") does everything except attesting and publishing, and keeps the archives as the run's `rust-release-dist`
artifact.

Check a downloaded archive came from this repository, built by the shared release workflow:

```sh
shasum -a 256 -c checksums.txt --ignore-missing
gh attestation verify ci-example-v0.4.1-x86_64-unknown-linux-gnu.tar.gz \
  --repo A2-ai/rust-build-ci-example \
  --signer-workflow A2-ai/release-workflows/.github/workflows/rust-release.yml
```

The signer is the shared workflow, not this repository's `release.yml`, because the signing happens there.

## Running it

```sh
cargo run --bin ci-example -- --version
cargo run --bin ci-example -- self-test
```

## Not covered yet

- Windows on arm64, and a clean-machine run of the Windows binary.
- A run on a real oldest system (RHEL 8 or 9 kernel, macOS 11): the checks test declarations and userspace.
- aws-lc-rs, the TLS provider rustls now recommends over ring, which needs cmake to build.
