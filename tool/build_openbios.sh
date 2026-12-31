#!/usr/bin/env bash
# Builds OpenBIOS, the free PS1 BIOS written from scratch by the pcsx-redux
# project (MIT), at a fixed commit.
#
#   tool/build_openbios.sh <output folder>   # openbios.bin and its licence
#
# Needs gcc-mipsel-linux-gnu and g++-mipsel-linux-gnu (Ubuntu 24.04 has them).
set -euo pipefail
COMMIT=cbca032537e4bde59c2a78da7e03ce285239bccd
OUT="${1:?usage: $0 <output folder>}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"
git -C "$WORK" init -q nugget
cd "$WORK/nugget"
git remote add origin https://github.com/pcsx-redux/nugget
git fetch -q --depth 1 origin "$COMMIT"
git checkout -q FETCH_HEAD
git submodule update -q --init --recursive --depth 1
# Debian/Ubuntu binutils call the format elf32-tradlittlemips.
grep -rl 'elf32-littlemips' . --include='*.mk' --include=Makefile | xargs sed -i 's/elf32-littlemips/elf32-tradlittlemips/g'
make -C openbios -j4 PREFIX=mipsel-linux-gnu >&2
cp openbios/openbios.bin "$OUT/openbios.bin"
cp LICENSE "$OUT/OPENBIOS-LICENSE.txt"
ls -l "$OUT"
