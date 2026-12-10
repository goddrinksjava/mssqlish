#!/bin/sh
set -eu

# Builds the host's libtdsproto archive and copies it where the Odin package's
# bindings.odin looks for it. Run this once before `odin build`.

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)

# The tdsproto checkout this package links against: TDSPROTO_DIR if set, else
# beside this repository or inside it.
tdsproto=${TDSPROTO_DIR:-}
if [ -z "$tdsproto" ]; then
	for candidate in "$root/tdsproto" "$root/../tdsproto"; do
		if [ -f "$candidate/build.sh" ]; then
			tdsproto=$candidate
			break
		fi
	done
fi
if [ -z "$tdsproto" ] || [ ! -f "$tdsproto/build.sh" ]; then
	echo "build_libs.sh: no tdsproto checkout found; set TDSPROTO_DIR" >&2
	exit 1
fi

sh "$tdsproto/build.sh" release

case "$(uname -s)" in
	Linux)  os=Linux ;;
	Darwin) os=Darwin ;;
	*) echo "build_libs.sh: unsupported host; build libtdsproto with your toolchain and copy the archive into lib/<OS>_<ARCH>/" >&2; exit 1 ;;
esac
case "$(uname -m)" in
	x86_64|amd64) arch=amd64 ;;
	arm64|aarch64) arch=arm64 ;;
	*) echo "build_libs.sh: unsupported host architecture" >&2; exit 1 ;;
esac

out="$here/lib/${os}_${arch}"
mkdir -p "$out"
cp "$tdsproto/build/libtdsproto.a" "$out/libtdsproto.a"
echo "copied $out/libtdsproto.a"

# Cross-compiling (author side), for example with Zig:
#
#   cd tdsproto
#   mkdir -p build/x
#   for f in src/*.c; do
#       zig cc -target aarch64-linux-gnu -std=c11 -O2 -Iinclude -Isrc -c "$f" -o "build/x/$(basename "$f" .c).o"
#   done
#   llvm-ar rcs build/x/libtdsproto.a build/x/*.o
#
# Copy build/x/libtdsproto.a into lib/Linux_arm64/ (and likewise for other
# targets). The archive format must match the linker Odin uses on that target:
# a COFF .lib for Windows, Mach-O .a for Darwin, ELF .a for Linux.
