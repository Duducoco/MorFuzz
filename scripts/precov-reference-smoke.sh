#!/usr/bin/env bash
set -euo pipefail

artifact=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
library_root=$(realpath -e -- "${MORFUZZ_PRERELEASE:-$artifact/morfuzz_bin}")
if [[ ! -s $library_root/cj/lib/libcustomext.so ]]; then
    printf 'Missing the MorFuzz artifact library %s/cj/lib/libcustomext.so\n' "$library_root" >&2
    exit 1
fi
if [[ -z ${RISCV:-} ]]; then
    compiler=$(command -v riscv64-unknown-elf-gcc)
    RISCV=$(dirname -- "$(dirname -- "$(realpath -e -- "$compiler")")")
fi
export RISCV
export MORFUZZ_PRERELEASE="$library_root"

mkdir -p -- "$artifact/build"
output=$(mktemp -d -- "$artifact/build/precov-reference.XXXXXXXX")
printf 'Results: %s\n' "$output"
cp -a -- "$artifact/src/table2/rocket" "$output/rocket"
cp -a -- "$artifact/src/table2/bugs/basic" "$output/basic"
testcase=$output/basic/testcase
if ! timeout --kill-after=10s "${PRECOV_REFERENCE_TIMEOUT:-180}s" \
    make -C "$output/rocket" -f Makefile -f /dev/stdin \
    BUILD="$output/vcs" ROCKET_BUILD="$output/rocket/vsrc" TESTCASE_ELF="$testcase" \
    "VSIM_OPTION=+uart_tx=1 +testcase=$testcase" vcs > "$output/run.log" 2>&1 <<'MAKEFILE'
override VCS_OPTION := $(subst -std=c++17,-std=c++17 -D_GLIBCXX_USE_CXX11_ABI=0,$(filter-out +define+DEBUG_FSDB,$(VCS_OPTION)))
MAKEFILE
then
    printf 'MorFuzz reference test failed. See %s/run.log\n' "$output" >&2
    exit 1
fi
rg '^\*\*\* PASSED \*\*\*' "$output/run.log"
