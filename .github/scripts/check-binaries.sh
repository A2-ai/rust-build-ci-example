#!/bin/sh
# Checks release binaries on the machine they were built for, before they are packaged.
#
#   check-binaries.sh TARGET DIR
#
# For each binary in $BINS (default: ci-example ci-example-server) in DIR:
# - `--version` prints "NAME VERSION (COMMIT)". The commit must be $EXPECT_COMMIT when that is set, and on a tag
#   build ($GITHUB_REF_TYPE = tag) "vVERSION" must be the tag ($GITHUB_REF_NAME).
# - `self-test` passes: it runs every native dependency with known answers.
# - It links as its target promises:
#   - *-linux-gnu: every versioned glibc symbol is at most $GLIBC_MAX (required for these targets);
#   - *-linux-musl: fully static, with no interpreter and no shared libraries;
#   - *-apple-darwin: only system libraries, and a minimum macOS of $MACOS_MIN when that is set;
#   - *-windows-msvc: the C runtime linked in, so no Visual C++ runtime DLLs are needed. Uses `dumpbin` at $DUMPBIN.
set -eu

target=$1
dir=$2
bins=${BINS:-ci-example ci-example-server}
failed=0

fail() {
    echo "FAIL  $*"
    failed=1
}

# Prints the larger of two dotted versions.
max_version() {
    printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1
}

exe=
case $target in *-windows-*) exe=.exe ;; esac

for name in $bins; do
    bin=$dir/$name$exe
    echo "== $name ($target)"
    [ -x "$bin" ] || { fail "$bin is missing"; continue; }

    line=$("$bin" --version)
    echo "$line"
    set -- $line
    if [ "$#" -ne 3 ] || [ "$1" != "$name" ]; then
        fail "--version should print '$name VERSION (COMMIT)'"
    else
        version=$2
        commit=$(echo "$3" | tr -d '()')
        if [ -n "${EXPECT_COMMIT:-}" ] && [ "$commit" != "$EXPECT_COMMIT" ]; then
            fail "commit is $commit, want $EXPECT_COMMIT"
        fi
        if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "v$version" != "${GITHUB_REF_NAME:-}" ]; then
            fail "version v$version does not match the tag ${GITHUB_REF_NAME:-}"
        fi
    fi

    "$bin" self-test || fail "self-test"

    case $target in
    *-linux-gnu)
        [ -n "${GLIBC_MAX:-}" ] || { fail "GLIBC_MAX is not set"; continue; }
        needed=$(objdump -T "$bin" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -u \
            | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
        echo "glibc: needs $needed, allowed $GLIBC_MAX"
        if [ "$(max_version "$needed" "$GLIBC_MAX")" != "$GLIBC_MAX" ]; then
            fail "needs glibc $needed, more than $GLIBC_MAX"
        fi
        ;;
    *-linux-musl)
        if readelf -l "$bin" | grep -q 'INTERP'; then fail "has a program interpreter: not static"; fi
        if readelf -d "$bin" 2>/dev/null | grep -q 'NEEDED'; then fail "needs shared libraries: not static"; fi
        echo "linkage: static"
        ;;
    *-apple-darwin)
        otool -L "$bin"
        others=$(otool -L "$bin" | tail -n +2 | awk '{print $1}' | grep -v -e '^/usr/lib/' -e '^/System/' || true)
        [ -z "$others" ] || fail "links outside the system: $others"
        minos=$(otool -l "$bin" | awk '/LC_BUILD_VERSION/{found=1} found && $1=="minos"{print $2; exit}')
        echo "minimum macOS: $minos"
        if [ -n "${MACOS_MIN:-}" ] && [ "$minos" != "$MACOS_MIN" ]; then
            fail "minimum macOS is $minos, want $MACOS_MIN"
        fi
        ;;
    *-windows-msvc)
        [ -n "${DUMPBIN:-}" ] || { fail "DUMPBIN is not set"; continue; }
        dlls=$("$(cygpath -u "$DUMPBIN")" -nologo -dependents "$bin" | tr -d '\r' | awk 'tolower($1) ~ /\.dll$/ {print $1}')
        echo "DLLs:" $dlls
        runtime=$(echo "$dlls" | grep -i -e '^vcruntime' -e '^msvcp' -e '^api-ms-win-crt' -e '^ucrtbase' || true)
        [ -z "$runtime" ] || fail "needs the C runtime DLLs:" $runtime
        ;;
    *)
        fail "no linkage check for $target"
        ;;
    esac
done

exit $failed
