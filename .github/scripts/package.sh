#!/bin/sh
# Packs each binary on its own, as NAME-vVERSION-TARGET.tar.gz (.zip on Windows) holding just the binary, so a
# consumer can fetch one program for one platform and pin its checksum.
#
#   package.sh TARGET DIR OUT
set -eu

target=$1
dir=$2
out=$3
bins=${BINS:-ci-example ci-example-server}
mkdir -p "$out"

for name in $bins; do
    case $target in
    *-windows-*)
        version=$("$dir/$name.exe" --version | awk '{print $2}' | tr -d '\r')
        archive=$out/$name-v$version-$target.zip
        # Windows' own tar (bsdtar) writes a zip when the name ends in .zip. Git Bash puts GNU tar first on the PATH,
        # which cannot, so this names Windows' one.
        "$(cygpath -u "$SYSTEMROOT")/System32/tar.exe" -a -cf "$archive" -C "$dir" "$name.exe"
        ;;
    *)
        version=$("$dir/$name" --version | awk '{print $2}')
        archive=$out/$name-v$version-$target.tar.gz
        tar -czf "$archive" -C "$dir" "$name"
        ;;
    esac
    echo "$archive"
done
