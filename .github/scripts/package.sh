#!/bin/sh
# Packs each binary on its own, as NAME-vVERSION-TARGET.tar.gz holding just the binary, so a consumer can fetch one
# program for one platform and pin its checksum.
#
#   package.sh TARGET DIR OUT
set -eu

target=$1
dir=$2
out=$3
bins=${BINS:-ci-example ci-example-server}
mkdir -p "$out"

for name in $bins; do
    version=$("$dir/$name" --version | awk '{print $2}')
    archive=$out/$name-v$version-$target.tar.gz
    tar -czf "$archive" -C "$dir" "$name"
    echo "$archive"
done
