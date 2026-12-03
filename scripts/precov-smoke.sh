#!/usr/bin/env bash
set -euo pipefail

artifact=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
workspace=$(cd -- "${PRECOV_ROOT:-$artifact/../..}" && pwd)
builds=${PRECOV_BUILDS:-$workspace/dv/out/builds}
corpus=${PRECOV_CORPUS:-$workspace/dv/out/coverage/training-corpus/tests}
target=${1:-all}

if [[ $# -gt 2 ]]; then
    printf 'Usage: bash %s [all|rocket|e603|c910|VexRiscv] [new-output-directory]\n' "$0" >&2
    exit 2
fi

case "$target" in
    all) targets=(rocket e603 c910 VexRiscv) ;;
    rocket|e603|c910|VexRiscv) targets=("$target") ;;
    *) printf 'Unknown DUT: %s\n' "$target" >&2; exit 2 ;;
esac

declare -A cases=(
    [rocket]=rocket_mmode_integer_1000_0
    [e603]=e603_integer_1000_0
    [c910]=c910_machine_2000_0
    [VexRiscv]=integer_200_0
)

for dut in "${targets[@]}"; do
    source_build=$builds/$dut
    if [[ ! -f $source_build/build-ready || ! -x $source_build/simv ||
          ! -d $source_build/simv.daidir || ! -d $source_build/coverage.vdb ||
          ! -s $source_build/points.xz || ! -f $corpus/$dut/${cases[$dut]}.S ||
          ! -f $workspace/dv/vcs/$dut/run.sh ]]; then
        printf 'Incomplete runner, build, or fixed test input for %s under %s and %s\n' \
            "$dut" "$builds" "$corpus" >&2
        exit 1
    fi
done

if [[ $# == 2 ]]; then
    output=$(realpath -m -- "$2")
    mkdir -- "$output"
else
    mkdir -p -- "$artifact/build"
    output=$(mktemp -d -- "$artifact/build/precov-smoke.XXXXXXXX")
fi
printf 'Results: %s\n' "$output"

run_case() (
    set -e
    dut=$1
    name=${cases[$dut]}
    source_build=$builds/$dut
    run_root=$output/$dut
    mkdir -p -- "$run_root"
    build=$(mktemp -d -- "$run_root/.build.XXXXXXXX")
    trap 'rm -rf -- "$build"' EXIT
    cp -aL -- "$source_build/"{build-ready,simv,simv.daidir,coverage.vdb,points.xz} "$build/"
    test_data=$build/coverage.vdb/snps/coverage/db/testdata
    if [[ -d $test_data ]]; then
        rm -r -- "$test_data"
        mkdir -- "$test_data"
    fi
    if [[ $dut == rocket ]]; then
        export ROCKET_TEST_ENV=${ROCKET_TEST_ENV:-$source_build/test-env}
    elif [[ $dut == c910 && ! -d ${TOOL_EXTENSION:-} ]]; then
        unset TOOL_EXTENSION
    fi
    (cd -- "$build" && sha256sum -- simv points.xz) > "$run_root/build.sha256"
    cp -- "$build/points.xz" "$run_root/points.xz"
    timeout --kill-after=10s "${PRECOV_SMOKE_TIMEOUT:-120}s" \
        bash "$workspace/dv/vcs/$dut/run.sh" run "$build" "$name" \
        "$corpus/$dut/$name.S" "$run_root/run"
    PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$workspace/dv/vcs" python3 -c '
import json
import lzma
from pathlib import Path
import sys

from vector_diversity import read_vector

run_root = Path(sys.argv[1])
with lzma.open(run_root / "points.xz", "rt") as stream:
    points = json.loads(stream.readline())
layout, _ = read_vector(run_root / "run" / "hits.bin")
if layout != (points["build_id"], points["bit_count"]):
    sys.exit("Coverage bitmap does not match the copied VCS point table")
' "$run_root"
)

status=0
for dut in "${targets[@]}"; do
    run_case "$dut" > "$output/$dut.log" 2>&1 &
    worker=$!
    if wait "$worker"; then
        printf '%s PASS\n' "$dut"
    else
        printf '%s FAIL (%s)\n' "$dut" "$output/$dut.log" >&2
        status=1
    fi
done
exit "$status"
