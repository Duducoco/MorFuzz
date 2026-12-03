#!/usr/bin/env bash
set -euo pipefail

artifact=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
workspace=$(cd -- "${PRECOV_ROOT:-$artifact/../..}" && pwd)
adapters=$artifact/precov
source_builds=${PRECOV_BUILDS:-$workspace/dv/out/builds}
library_root=$(realpath -e -- "${MORFUZZ_PRERELEASE:-$artifact/morfuzz_bin}")
case ${1:-all} in
    all) targets=(rocket e603 VexRiscv c910) ;;
    rocket|e603|VexRiscv|c910) targets=("$1") ;;
    *) printf 'Unknown DUT: %s\n' "$1" >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then
    printf 'Usage: bash %s [all|rocket|e603|VexRiscv|c910]\n' "$0" >&2
    exit 2
fi

mkdir -p -- "$artifact/build"
output=$(mktemp -d -- "$artifact/build/precov-cosim.XXXXXXXX")
printf 'Results: %s\n' "$output"
library=$library_root/cj/lib
headers=$library_root/cj/include
g++ -std=c++17 -D_GLIBCXX_USE_CXX11_ABI=0 \
    -I"$headers/cosim" -I"$headers/fesvr" -I"$headers/riscv" -I"$headers/softfloat" \
    "$adapters/reference.cc" "$library/"{libcosim,libriscv,libdisasm,libsoftfloat,libfesvr,libfdt}.a \
    -ldl -pthread -o "$output/reference" > "$output/reference-build.log" 2>&1 || {
    printf 'Reference build failed. See %s/reference-build.log\n' "$output" >&2
    exit 1
}

export PRECOV_REAL_VCS
PRECOV_REAL_VCS=$(command -v "${VCS:-vcs}")
export PRECOV_MONITOR=$adapters/monitor.sv
export VCS=$adapters/vcs

run_case() (
    dut=$1
    adapter=$dut
    isa=rv64imac_zicsr_zifencei
    case $dut in
        rocket)
            export ROCKET_VCS_RTL=${ROCKET_VCS_RTL:-$source_builds/rocket/rtl}
            export ROCKET_TEST_ENV=${ROCKET_TEST_ENV:-$source_builds/rocket/test-env}
            if [[ -z ${SPIKE_ROOT:-} ]]; then
                spike=$(realpath -e -- "$(command -v spike)")
                export SPIKE_ROOT=${spike%/bin/*}
            fi
            ;;
        VexRiscv)
            adapter=genfull
            isa=rv32im_zicsr_zifencei
            export GENFULL_RTL=${GENFULL_RTL:-$source_builds/$dut/rtl/VexRiscv.v}
            ;;
        c910)
            if [[ ! -d ${TOOL_EXTENSION:-} ]]; then
                export TOOL_EXTENSION=$workspace/openc910/tools/xuantie-gnu/bin
            fi
            ;;
    esac
    export PRECOV_BIND=$adapters/$adapter.sv
    run_root=$output/$dut
    mkdir -- "$run_root"
    fixture=$run_root/fixture.S
    awk -v payload="$adapters/payload.inc" '
        $0 == "    .include \"payload.inc\"" {
            while ((getline line < payload) > 0) print line
            next
        }
        { print }
    ' "$adapters/$adapter.S" > "$fixture"
    runner=$workspace/dv/vcs/$dut/run.sh
    timeout --kill-after=10s "${PRECOV_COSIM_BUILD_TIMEOUT:-600}s" \
        env PATH="$adapters:$PATH" bash "$runner" build "$run_root/build"
    timeout --kill-after=10s "${PRECOV_COSIM_RUN_TIMEOUT:-120}s" \
        bash "$runner" run "$run_root/build" precov_fixed "$fixture" "$run_root/run"

    elf=$run_root/run/program.elf
    begin=$(nm -P "$elf" | awk '$1 == "precov_begin" { print $3 }')
    end=$(nm -P "$elf" | awk '$1 == "precov_end" { print $3 }')
    [[ -n $begin && -n $end && -s $run_root/run/hits.bin ]]
    reference_elf=$elf
    pc_offset=0
    if [[ $dut == c910 ]]; then
        reference_elf=$run_root/reference.elf
        pc_offset=80000000
        "$TOOL_EXTENSION/riscv64-unknown-elf-objcopy" --change-addresses="0x$pc_offset" \
            "$elf" "$reference_elf"
    fi
    cd -- "$run_root"
    LD_LIBRARY_PATH="$library${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        timeout --kill-after=10s 30s "$output/reference" "$reference_elf" "$isa" "$begin" "$end" \
        "$run_root/run/run.log" "$pc_offset" > "$run_root/reference.log" 2>&1
)

status=0
for dut in "${targets[@]}"; do
    run_case "$dut" > "$output/$dut.log" 2>&1 &
    worker=$!
    if wait "$worker"; then
        printf '%s PASS\n' "$dut"
    else
        printf '%s FAIL (%s)\n' "$dut" "$output/$dut" >&2
        status=1
    fi
done
exit "$status"
