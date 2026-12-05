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
  ([`build-in-alpine.sh`](.github/scripts/build-in-alpine.sh)): with an Alpine container job on the arm64 runner,
  `actions/checkout` failed to start
  ([run 47568545740](https://github.com/A2-ai/rust-build-ci-example/actions/runs/47568545740)).
- **Windows links the C runtime in** (`+crt-static`), so a binary runs without the Visual C++ redistributable.
- **One pinned toolchain** (`RUST_TOOLCHAIN` in the workflow) for every target. Move it on purpose.
- **Actions are pinned to commit hashes**, and Dependabot moves them. Container images (`almalinux:8`, `alpine:3`,
  ...) are not pinned, so they get security updates; the verify job logs the digest it ran. The builds are locked
  (`--locked`, one toolchain) but not byte-for-byte reproducible: runner images, OS packages and archive timestamps
  still vary.
- **One archive per binary per target**, `NAME-vVERSION-TARGET.tar.gz` (a `.zip` on Windows) holding just the
  binary, plus `checksums.txt`. A consumer can fetch one program for one platform and pin its checksum.

## Checks before publishing

[`release.yml`](.github/workflows/release.yml) runs, in order:

1. **Plan**: reads the version, and on a tag stops unless the tag is `v` + that version.
2. **Test**: `cargo test --locked` with the release toolchain, on the commit being released.
3. **Build and check**, per target, on the build machine. [`check-binaries.sh`](.github/scripts/check-binaries.sh)
   runs each binary and reads its headers:
   - `--version` is exactly `NAME VERSION (COMMIT)`, with the commit being built;
   - `self-test` checks each native dependency against answers from outside it: published SHA-256, AES-256-GCM and
     BLAKE3 vectors, a tampered message that must be refused, and gzip and zip files packed by the system's own tools.
     It runs on one CPU and without network, so it reaches only that CPU's assembly paths, and the TLS check builds a
     client configuration but makes no connection;
   - architecture, and linkage: a gnu binary needs no glibc newer than its floor and no library outside glibc; a musl
     binary has no interpreter and no shared libraries; a macOS binary links only system libraries and declares
     macOS 11; a Windows binary imports only Windows system DLLs, so no C runtime DLL.

   Every inspection fails closed: if `objdump`, `readelf`, `otool` or `dumpbin` fails or prints nothing usable, the
   check fails. These read what the binary declares; they do not prove it runs on the oldest system it declares.
   [`package.sh`](.github/scripts/package.sh) then lists each archive back and requires exactly its one binary.
4. **Verify**: each Linux archive, as the build uploaded it, is unpacked on its own and run in a clean image with no
   build tools: the gnu ones in the OS of their floor, the musl ones in `busybox`, which has no C library to lend
   them. That is the OS's userspace on the runner's kernel and CPU, not a full install of it.
5. **Release**: stops unless it received exactly one archive per binary per target, then writes `checksums.txt`. Only
   on a pushed tag `vX.Y.Z`, it attests provenance for every archive, checks the tag still names the commit that was
   built, and publishes. A version with a `-` (`v1.2.0-rc.1`) is a pre-release.

A manual run (Actions, Release, "Run workflow") does steps 1 to 5 except attesting and publishing, and keeps the
archives as the run's `dist` artifact. Use that to try a change.

Check a downloaded archive came from this repository's release workflow:

```sh
gh attestation verify ci-example-v0.3.0-x86_64-unknown-linux-gnu.tar.gz \
  --repo A2-ai/rust-build-ci-example \
  --signer-workflow A2-ai/rust-build-ci-example/.github/workflows/release.yml
```

## Running it

```sh
cargo run --bin ci-example -- --version
cargo run --bin ci-example -- self-test
```

## Not covered yet

- Windows on arm64, and a clean-machine run of the Windows binary.
- A run on a real oldest system (RHEL 8 or 9 kernel, macOS 11): the checks above test declarations and userspace.
- Intel macOS (`x86_64-apple-darwin`).
- aws-lc-rs, the TLS provider rustls now recommends over ring, which needs cmake to build.
