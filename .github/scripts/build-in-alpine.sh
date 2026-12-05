#!/bin/sh
# Builds, checks and packages one musl target inside an Alpine container, where musl is the system C library.
# The release workflow runs it with `docker run alpine`, from the checkout mounted at the working directory:
#
#   build-in-alpine.sh TARGET
#
# GitHub's JavaScript actions (checkout, upload) cannot run inside an Alpine container on arm64 runners, so those
# stay on the runner and only this script runs in Alpine.
set -eu

target=$1
apk add --no-cache build-base git curl tar gzip binutils >/dev/null
# The checkout belongs to the runner's user, not the container's root.
git config --global --add safe.directory "$PWD"
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    | sh -s -- -y --profile minimal --default-toolchain "$RUST_TOOLCHAIN"
. "$HOME/.cargo/env"
rustup target add "$target"
rustc -vV
cargo build --release --locked --target "$target" --bins

EXPECT_COMMIT=$(echo "$GITHUB_SHA" | cut -c1-7) sh .github/scripts/check-binaries.sh "$target" "target/$target/release"
sh .github/scripts/package.sh "$target" "target/$target/release" dist
