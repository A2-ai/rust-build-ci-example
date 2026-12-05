#!/bin/sh
# Checks release binaries on the machine they were built for, before they are packaged.
#
#   check-binaries.sh TARGET DIR
#
# For each binary in $BINS in DIR:
# - `--version` prints one line, "NAME VERSION (COMMIT)", where COMMIT is $EXPECT_COMMIT (seven hex digits) and, on a
#   tag build ($GITHUB_REF_TYPE = tag), "vVERSION" is the tag ($GITHUB_REF_NAME).
# - `self-test` passes: it runs every native dependency against answers from outside it.
# - It is built for the target's architecture, and links as its target promises:
#   - *-linux-gnu: every versioned glibc symbol is at most $GLIBC_MAX, and it needs only glibc's own libraries;
#   - *-linux-musl: fully static, with no interpreter and no shared libraries;
#   - *-apple-darwin: only libraries in /usr/lib and /System/Library, and a minimum macOS of exactly $MACOS_MIN;
#   - *-windows-msvc: only Windows system DLLs (the list below, plus any in $EXTRA_SYSTEM_DLLS), so no C runtime DLL
#     and nothing installed on the build machine alone. Uses `dumpbin` at $DUMPBIN.
#
# Fails closed: every inspection's output is captured and checked before it is parsed, so a missing or failing tool
# fails the check instead of producing an empty, passing answer. The linkage checks read what the binary declares; they
# do not prove it runs on the oldest system it declares. The release workflow's verify job covers that for Linux.
set -eu

target=$1
dir=$2
bins=${BINS:?BINS lists the binaries to check}
failed=0

fail() {
    echo "FAIL  $*"
    failed=1
}

# Prints the larger of two dotted versions.
max_version() {
    printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1
}

case $bins in *[![:space:]]*) ;; *) echo "FAIL  BINS is blank"; exit 1 ;; esac
case ${EXPECT_COMMIT:-} in
[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
*) echo "FAIL  EXPECT_COMMIT must be the commit's first seven hex digits, not '${EXPECT_COMMIT:-}'"; exit 1 ;;
esac

exe=
case $target in *-windows-*) exe=.exe ;; esac

# What `readelf -h` and `dumpbin -headers` call each architecture.
case $target in
x86_64-*) elf_machine='Advanced Micro Devices X86-64'; mach_arch=x86_64; pe_machine='(x64)' ;;
aarch64-*) elf_machine='AArch64'; mach_arch=arm64; pe_machine='(ARM64)' ;;
*) echo "FAIL  no architecture check for $target"; exit 1 ;;
esac

# Windows DLLs every supported Windows has. api-ms-win-core-* are API sets of the OS itself; api-ms-win-crt-* are the
# C runtime and are deliberately not here.
system_dlls="kernel32.dll ntdll.dll advapi32.dll bcrypt.dll bcryptprimitives.dll crypt32.dll ncrypt.dll secur32.dll
    ws2_32.dll userenv.dll shell32.dll ole32.dll oleaut32.dll user32.dll ${EXTRA_SYSTEM_DLLS:-}"

for name in $bins; do
    bin=$dir/$name$exe
    echo "== $name ($target)"
    [ -f "$bin" ] && [ -x "$bin" ] || { fail "$bin is missing"; continue; }

    if out=$("$bin" --version); then
        line=$(printf '%s' "$out" | tr -d '\r')
        if [ "$(printf '%s\n' "$line" | wc -l | tr -d ' ')" != 1 ]; then
            fail "--version printed more than one line: $line"
        elif ! printf '%s\n' "$line" | grep -Eq "^$name [0-9]+\.[0-9]+\.[0-9]+[-+.0-9A-Za-z]* \([0-9a-f]{7}\)\$"; then
            fail "--version printed '$line', want '$name VERSION (COMMIT)'"
        else
            echo "$line"
            version=$(printf '%s\n' "$line" | cut -d' ' -f2)
            commit=$(printf '%s\n' "$line" | cut -d' ' -f3 | tr -d '()')
            [ "$commit" = "$EXPECT_COMMIT" ] || fail "commit is $commit, want $EXPECT_COMMIT"
            if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "v$version" != "${GITHUB_REF_NAME:-}" ]; then
                fail "version v$version does not match the tag ${GITHUB_REF_NAME:-}"
            fi
        fi
    else
        fail "--version exited with an error"
    fi

    "$bin" self-test || fail "self-test"

    case $target in
    *-linux-gnu | *-linux-musl)
        header=$(readelf -hW "$bin") || { fail "readelf -h failed"; continue; }
        case $header in *"Machine:"*"$elf_machine"*) ;; *) fail "not an $elf_machine ELF binary" ;; esac
        segments=$(readelf -lW "$bin") || { fail "readelf -l failed"; continue; }
        case $segments in *"Program Headers:"*) ;; *) fail "readelf -l listed no program headers"; continue ;; esac
        dynamic=$(readelf -dW "$bin") || { fail "readelf -d failed"; continue; }
        ;;
    esac

    case $target in
    *-linux-gnu)
        [ -n "${GLIBC_MAX:-}" ] || { fail "GLIBC_MAX is not set"; continue; }
        symbols=$(objdump -T "$bin") || { fail "objdump -T failed"; continue; }
        needed=$(printf '%s\n' "$symbols" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -u \
            | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
        if [ -z "$needed" ]; then
            fail "found no versioned glibc symbols: this is not a glibc binary"
        else
            echo "glibc: needs $needed, allowed $GLIBC_MAX"
            if [ "$(max_version "$needed" "$GLIBC_MAX")" != "$GLIBC_MAX" ]; then
                fail "needs glibc $needed, more than $GLIBC_MAX"
            fi
        fi
        libs=$(printf '%s\n' "$dynamic" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
        echo "shared libraries:" $libs
        [ -n "$libs" ] || fail "needs no shared libraries: this is not a dynamic glibc binary"
        for lib in $libs; do
            case $lib in
            libc.so.6 | libm.so.6 | libpthread.so.0 | libdl.so.2 | librt.so.1 | libgcc_s.so.1 | ld-linux-*.so.*) ;;
            *) fail "needs $lib, which is not part of glibc" ;;
            esac
        done
        ;;
    *-linux-musl)
        case $segments in *INTERP*) fail "has a program interpreter: not static" ;; esac
        case $dynamic in *"(NEEDED)"*) fail "needs shared libraries: not static" ;; esac
        echo "linkage: static"
        ;;
    *-apple-darwin)
        archs=$(lipo -archs "$bin") || { fail "lipo failed"; continue; }
        [ "$archs" = "$mach_arch" ] || fail "architectures are '$archs', want $mach_arch"
        libs=$(otool -L "$bin") || { fail "otool -L failed"; continue; }
        echo "$libs"
        case $libs in *"/usr/lib/libSystem.B.dylib"*) ;; *) fail "otool -L did not list libSystem" ;; esac
        others=$(printf '%s\n' "$libs" | tail -n +2 | awk '{print $1}' \
            | grep -v -e '^/usr/lib/' -e '^/System/Library/' || true)
        [ -z "$others" ] || fail "links outside the system: $others"
        [ -n "${MACOS_MIN:-}" ] || { fail "MACOS_MIN is not set"; continue; }
        commands=$(otool -l "$bin") || { fail "otool -l failed"; continue; }
        minos=$(printf '%s\n' "$commands" | awk '/LC_BUILD_VERSION/{found=1} found && $1=="minos"{print $2; exit}')
        echo "minimum macOS: $minos"
        [ "$minos" = "$MACOS_MIN" ] || fail "minimum macOS is '$minos', want $MACOS_MIN"
        ;;
    *-windows-msvc)
        [ -n "${DUMPBIN:-}" ] || { fail "DUMPBIN is not set"; continue; }
        dumpbin=$(cygpath -u "$DUMPBIN")
        headers=$("$dumpbin" -nologo -headers "$bin") || { fail "dumpbin -headers failed"; continue; }
        case $headers in *"machine $pe_machine"*) ;; *) fail "not a $pe_machine executable" ;; esac
        deps=$("$dumpbin" -nologo -dependents "$bin") || { fail "dumpbin -dependents failed"; continue; }
        deps=$(printf '%s\n' "$deps" | tr -d '\r')
        case $deps in *"Image has the following dependencies"*) ;; *) fail "dumpbin listed no dependencies"; continue ;; esac
        dlls=$(printf '%s\n' "$deps" | awk 'tolower($1) ~ /\.dll$/ {print tolower($1)}' | sort -u)
        echo "DLLs:" $dlls
        [ -n "$dlls" ] || fail "dumpbin listed no DLLs"
        for dll in $dlls; do
            case " $(echo $system_dlls) " in
            *" $dll "*) ;;
            *) case $dll in api-ms-win-core-*) ;; *) fail "imports $dll, which is not a Windows system DLL" ;; esac ;;
            esac
        done
        ;;
    *)
        fail "no linkage check for $target"
        ;;
    esac
done

exit $failed
