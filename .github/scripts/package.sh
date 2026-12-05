#!/bin/sh
# Packs each binary on its own, as NAME-vVERSION-TARGET.tar.gz (.zip on Windows) holding just the binary, so a
# consumer can fetch one program for one platform and pin its checksum. Then lists each archive back and fails unless
# it holds exactly that one file.
#
#   package.sh TARGET DIR OUT
set -eu

target=$1
dir=$2
out=$3
bins=${BINS:?BINS lists the binaries to package}
case $bins in *[![:space:]]*) ;; *) echo "BINS is blank" >&2; exit 1 ;; esac
mkdir -p "$out"

for name in $bins; do
    case $target in
    *-windows-*)
        file=$name.exe
        line=$("$dir/$file" --version)
        archive=$out/$name-v$(printf '%s\n' "$line" | tr -d '\r' | cut -d' ' -f2)-$target.zip
        # Windows' own tar (bsdtar) writes a zip when the name ends in .zip. Git Bash puts GNU tar first on the PATH,
        # which cannot, so this names Windows' one.
        tar=$(cygpath -u "$SYSTEMROOT")/System32/tar.exe
        "$tar" -a -cf "$archive" -C "$dir" "$file"
        listed=$("$tar" -tf "$archive")
        ;;
    *)
        file=$name
        line=$("$dir/$file" --version)
        archive=$out/$name-v$(printf '%s\n' "$line" | cut -d' ' -f2)-$target.tar.gz
        tar -czf "$archive" -C "$dir" "$file"
        listed=$(tar -tzf "$archive")
        ;;
    esac
    listed=$(printf '%s\n' "$listed" | tr -d '\r')
    if [ "$listed" != "$file" ]; then
        echo "$archive should hold just $file, but holds: $listed" >&2
        exit 1
    fi
    echo "$archive"
done
