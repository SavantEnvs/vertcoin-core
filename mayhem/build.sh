#!/usr/bin/env bash
#
# mayhem/build.sh — build Vertcoin Core's fuzz binary (sanitized, libFuzzer) + the normal-flags
# vertcoin-tx / vertcoin-util that mayhem/test.sh drives. Out-of-tree builds under mayhem/build/ (gitignored).
set -euo pipefail

[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
B="$SRC/mayhem/build"
mkdir -p "$B/fuzz" "$B/tests"

COMMON_CONF=(--without-gui --disable-bench --disable-zmq --without-miniupnpc --without-natpmp
             --without-bdb --disable-man --disable-ccache --disable-hardening --without-seccomp)

# Generate ./configure (in-tree, gitignored by upstream's .gitignore).
[ -x ./configure ] || ./autogen.sh

# 1) Sanitized fuzz binary. The ASan/UBSan flags and DWARF-3 apply to the whole project.
cd "$B/fuzz"
[ -f config.status ] || "$SRC/configure" "${COMMON_CONF[@]}" --enable-fuzz --with-sanitizers=fuzzer \
    CC="$CC" CXX="$CXX" \
    CFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -O1" CXXFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -O1" \
    LDFLAGS="$SANITIZER_FLAGS"
make -C src -j"$MAYHEM_JOBS" test/fuzz/fuzz

# Re-link with the LSan hook (lsan_off.cc), and once more against the run-once driver ("-standalone").
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$B/lsan_off.o"
# Extra harness TUs of ours (mayhem/*.cc|cpp) are compiled with the project's own fuzz-binary flags.
CPPFLAGS_ALL="$(echo 'print-%: ; @echo $($*)' | make -s -C "$B/fuzz/src" -f Makefile -f - \
    print-DEFS print-DEFAULT_INCLUDES print-test_fuzz_fuzz_CPPFLAGS print-AM_CXXFLAGS 2>/dev/null | sed -E 's/^[A-Za-z_]+=//' | tr '\n' ' ')"
EXTRA_OBJS=""
cd "$B/fuzz/src"
for f in verthash_standin utxo_snapshot_load; do
  src="$SRC/mayhem/$f.cc"; [ -f "$src" ] || src="$SRC/mayhem/$f.cpp"
  eval "$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -O1 -std=c++17 $CPPFLAGS_ALL -c \"$src\" -o \"$B/$f.o\""
  EXTRA_OBJS="$EXTRA_OBJS $B/$f.o"
done
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$B/standalone_main.o"
rm -f test/fuzz/fuzz
make V=1 test/fuzz/fuzz > "$B/link.log" 2>&1 || true
LINK="$(grep -E -- '--mode=link.* -o test/fuzz/fuzz ' "$B/link.log" | tail -1)"
[ -n "$LINK" ] || { echo "no link line found"; tail -20 "$B/link.log"; exit 1; }
eval "${LINK/ -o test\/fuzz\/fuzz / -o $SRC/fuzz } $B/lsan_off.o $EXTRA_OBJS -Wl,--wrap=main -Wl,--wrap=_Z14CheckDiskSpaceRKN2fs4pathEm"
STANDALONE="${LINK//-fsanitize=fuzzer/}"
eval "${STANDALONE/ -o test\/fuzz\/fuzz / -o $SRC/fuzz-standalone } $B/lsan_off.o $EXTRA_OBJS $B/standalone_main.o -Wl,--wrap=main -Wl,--wrap=_Z14CheckDiskSpaceRKN2fs4pathEm"

# 2) Normal-flags vertcoin-tx / vertcoin-util for the functional oracle (no sanitizers).
cd "$B/tests"
[ -f config.status ] || "$SRC/configure" "${COMMON_CONF[@]}" --disable-wallet --disable-tests --disable-fuzz-binary \
    CC="$CC" CXX="$CXX" CFLAGS="-O1 $COVERAGE_FLAGS" CXXFLAGS="-O1 $COVERAGE_FLAGS" LDFLAGS="$COVERAGE_FLAGS"
make -C src -j"$MAYHEM_JOBS" vertcoin-tx vertcoin-util
