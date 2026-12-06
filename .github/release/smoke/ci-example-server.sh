#!/bin/sh
# Smoke test for ci-example-server, run by the release workflow on the build machine and in the clean verify images:
#
#   sh ci-example-server.sh PATH_TO_BINARY
#
# with NAME, VERSION and TARGET set, in an empty working directory. POSIX sh: it also runs under busybox.
set -eu
bin=$1

# --version is the name, the version and a seven-digit commit.
line=$("$bin" --version | tr -d '\r')
commit=${line#"$NAME $VERSION ("}
commit=${commit%")"}
case $commit in
[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
*) echo "--version printed '$line', want '$NAME $VERSION (COMMIT)'"; exit 1 ;;
esac
[ "$line" = "$NAME $VERSION ($commit)" ] || { echo "--version printed '$line'"; exit 1; }

# self-test exercises each native dependency, mostly against answers from outside it (see the README).
"$bin" self-test
