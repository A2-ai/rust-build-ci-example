#!/bin/sh
# Runs each Linux archive of one target, as the build uploaded it, in a clean image (IMAGE) with no build tools. Each
# archive is unpacked into a directory of its own and must hold exactly its one binary, whose `--version` must be
# exactly "NAME VERSION (COMMIT)" and whose self-test must pass there.
#
#   verify-archives.sh TARGET IMAGE DIST VERSION COMMIT
set -eu

target=$1
image=$2
dist=$3
version=$4
commit=$5
bins=${BINS:?BINS lists the binaries}
failed=0

docker pull --quiet "$image"
echo "image: $(docker image inspect --format '{{index .RepoDigests 0}}' "$image")"

for name in $bins; do
    archive=$dist/$name-v$version-$target.tar.gz
    echo "== $archive"
    [ -f "$archive" ] || { echo "FAIL  missing"; failed=1; continue; }
    unpacked=$(mktemp -d)
    tar -xzf "$archive" -C "$unpacked"
    listed=$(ls -A "$unpacked")
    [ "$listed" = "$name" ] || { echo "FAIL  holds '$listed', want just $name"; failed=1; continue; }

    line=$(docker run --rm -v "$unpacked:/w:ro" "$image" "/w/$name" --version) || { echo "FAIL  --version"; failed=1; continue; }
    echo "$line"
    [ "$line" = "$name $version ($commit)" ] || { echo "FAIL  want '$name $version ($commit)'"; failed=1; }
    docker run --rm -v "$unpacked:/w:ro" "$image" "/w/$name" self-test || { echo "FAIL  self-test"; failed=1; }
done

exit $failed
