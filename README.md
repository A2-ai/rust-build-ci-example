# rust-build-ci-example

A small Rust workspace whose only job is to work out, and keep, a release setup for Rust command-line tools: which
targets, built where, linked against what, and how each binary is checked before it is published. It is meant to be
copied into real tools such as [rv](https://github.com/A2-ai/rv) and [pharos](https://github.com/A2-ai/pharos).

The code builds in seconds but carries the dependencies that make release builds hard: [ring](https://crates.io/crates/ring)
(through rustls) and [blake3](https://crates.io/crates/blake3) compile C and assembly, and there are two binaries in one
workspace, each with the commit in `--version`.

## Targets

| Target | Runner | Built in | Needs |
| --- | --- | --- | --- |
| `x86_64-unknown-linux-gnu` | `ubuntu-latest` | AlmaLinux 8 | glibc 2.28 (RHEL 8 and later) |
| `aarch64-unknown-linux-gnu` | `ubuntu-24.04-arm` | AlmaLinux 9 | glibc 2.34 (RHEL 9 and later) |
| `x86_64-unknown-linux-musl` | `ubuntu-latest` | Alpine, through `docker run` | nothing: static |
| `aarch64-unknown-linux-musl` | `ubuntu-24.04-arm` | Alpine, through `docker run` | nothing: static |
| `aarch64-apple-darwin` | `macos-latest` | the runner | macOS 11 |
| `x86_64-pc-windows-msvc` | `windows-latest` | the runner | Windows; no Visual C++ runtime |

Choices behind the table:

- **A glibc build runs in the oldest OS it supports.** A binary needs the newest glibc symbol versions it was linked
  against, so building on an old system is what sets the floor. x86_64 goes back to RHEL 8. arm64 servers are newer,
  so RHEL 9 is the floor there.
- **Everything is built natively, never cross-compiled.** The arm64 targets build on GitHub's arm64 runners. That
  needs no cross linker or cross C compiler, and the binary can be run where it was built.
- **musl builds use Alpine**, where musl is the system C library. Rust, the C compiler and the C library all agree, so
  the C in ring and blake3 builds with musl's own compiler, not with a glibc compiler pointed at musl. The job runs
  on the runner and only the build runs in Alpine
  ([`build-in-alpine.sh`](.github/scripts/build-in-alpine.sh)), because GitHub's JavaScript actions, such as
  checkout, cannot run inside an Alpine container on arm64 runners.
- **Windows links the C runtime in** (`+crt-static`), so a binary runs without the Visual C++ redistributable.
- **One pinned toolchain** (`RUST_TOOLCHAIN` in the workflow) for every target. Move it on purpose.
- **One archive per binary per target**, `NAME-vVERSION-TARGET.tar.gz` (a `.zip` on Windows) holding just the
  binary, plus `SHA256SUMS`.
  A consumer can fetch one program for one platform and pin its checksum.

## Checks before publishing

[`release.yml`](.github/workflows/release.yml) builds every target, then:

1. On the build machine, [`check-binaries.sh`](.github/scripts/check-binaries.sh) runs each binary:
   - `--version` names the binary, and gives the commit being built and, on a tag, the tag's version;
   - `self-test` runs each native dependency against known answers (SHA-256, AES-GCM, BLAKE3, a TLS client
     configuration, gzip and zip round trips), so a binary that links but computes wrongly fails here;
   - linkage: a gnu binary needs no glibc newer than its floor; a musl binary has no interpreter and no shared
     libraries; a macOS binary links only system libraries and says macOS 11; a Windows binary needs no C runtime
     DLL.
2. Each Linux archive, as downloaded, is unpacked and run in a clean image with no build tools: the gnu ones in the OS
   of their floor, the musl ones in `busybox`, which has no C library to lend them.
3. Only then, on a tag `vX.Y.Z`, the release is made, with `SHA256SUMS` and signed build provenance. A tag with a `-`
   (`v1.2.0-rc.1`) is a pre-release.

A manual run (Actions, Release, "Run workflow") does all of it except publishing, and keeps the archives as the run's
`dist` artifact. Use that to try a change.

Check a downloaded archive's provenance with:

```sh
gh attestation verify --owner A2-ai ci-example-v0.1.0-x86_64-unknown-linux-gnu.tar.gz
```

## Running it

```sh
cargo run --bin ci-example -- --version
cargo run --bin ci-example -- self-test
```

## Not covered yet

- Windows on arm64, and a clean-machine run of the Windows binary.
- Intel macOS (`x86_64-apple-darwin`).
- aws-lc-rs, the TLS provider rustls now recommends over ring, which needs cmake to build.
