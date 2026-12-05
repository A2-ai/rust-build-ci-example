#!/bin/sh
# Prints the archive names a release must contain, one per line, sorted: one per binary in $BINS per target in
# $TARGETS, at VERSION. The release job compares the archives it received with this list, so a target or binary that
# went missing, or an extra file, stops the release.
#
#   expected-assets.sh VERSION
set -eu

version=$1
bins=${BINS:?BINS lists the binaries}
targets=${TARGETS:?TARGETS lists the targets}
case $bins in *[![:space:]]*) ;; *) echo "BINS is blank" >&2; exit 1 ;; esac
case $targets in *[![:space:]]*) ;; *) echo "TARGETS is blank" >&2; exit 1 ;; esac

for target in $targets; do
    case $target in *-windows-*) ext=zip ;; *) ext=tar.gz ;; esac
    for name in $bins; do
        echo "$name-v$version-$target.$ext"
    done
done | sort
