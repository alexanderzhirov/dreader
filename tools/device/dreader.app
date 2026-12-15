#!/bin/sh
# Local native DReader launcher for PocketBook; no system configuration edits.
set -eu
case "$0" in
  /*) dir=${0%/*} ;;
  */*) dir="./${0%/*}" ;;
  *) dir=/mnt/ext1/applications ;;
esac
dir=$(CDPATH='' cd -P "${dir:-/}" && pwd -P)
root="$dir/dreader"
default_documents=/mnt/ext1
if [ -d /mnt/ext2 ]; then default_documents=/mnt; fi
documents=${DREADER_DOCUMENT_ROOT:-$default_documents}
[ ! -L "$root" ] && [ ! -L "$root/.state" ] && [ ! -L "$root/.cache" ] || exit 1
umask 077
mkdir -p "$root/.state" "$root/.cache"
log="$root/.state/dreader.log"
[ ! -L "$log" ] && [ ! -L "$log.previous" ] || exit 1
if [ -f "$log" ]; then mv -f "$log" "$log.previous"; fi
exec >"$log" 2>&1
# Use firmware-owned InkView libraries. Never supply SDK copies.
for libdir in /ebrmain/lib /usr/local/lib; do
    if [ -f "$libdir/libinkview.so" ]; then
        LD_LIBRARY_PATH="${LD_LIBRARY_PATH:+$LD_LIBRARY_PATH:}$libdir"
    fi
done
export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-/lib:/usr/lib}"
export PB740_D_RUNTIME_STATS="${PB740_D_RUNTIME_STATS:-1}"
printf 'DREADER_START %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
if [ "$#" -eq 1 ] && [ -f "$1" ]; then
    exec "$root/bin/pb740-dreader" "$root" "$documents" "$1"
fi
exec "$root/bin/pb740-dreader" "$root" "$documents"
