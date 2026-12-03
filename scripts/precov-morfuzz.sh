#!/usr/bin/env bash
set -euo pipefail

artifact=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
workspace=$(cd -- "${PRECOV_ROOT:-$artifact/../..}" && pwd)
target=${1:-all}
rounds=${2:-1}
[[ $rounds =~ ^[1-9][0-9]*$ ]] || {
    printf 'Usage: bash %s [all|genfull|rocket|e603|c910] [rounds]\n' "$0" >&2
    exit 2
}
case "$target" in
    all) targets=(genfull rocket e603 c910) ;;
    genfull|rocket|e603|c910) targets=("$target") ;;
    *) printf 'Unknown DUT: %s\n' "$target" >&2; exit 2 ;;
esac

build_root=${MORFUZZ_BUILD_ROOT:-$artifact/build/precov-morfuzz}
mutate=${MORFUZZ_MUTATE:-1}
mkdir -p -- "$build_root"
build_root=$(realpath -e -- "$build_root")
library=$artifact/morfuzz_bin/cj/lib
includes=$artifact/morfuzz_bin/cj/include
bridge=$artifact/morfuzz/bridge.cc
bridge_obj=$build_root/bridge.o
shared_lib=$build_root/libmorfuzzref.so
feedback_tool=$artifact/scripts/coverage-feedback.py
static_libs="$library/libcosim.a $library/libriscv.a $library/libdisasm.a $library/libsoftfloat.a $library/libfesvr.a $library/libfdt.a"

export SNPSLMD_LICENSE_FILE=${SNPSLMD_LICENSE_FILE:-27000@localhost.localdomain}
export VCS_HOME=${VCS_HOME:-$artifact/morfuzz/vcs-home}
export LD_LIBRARY_PATH=$VCS_HOME/linux64/lib:/home/apps/eda/synopsys/vcs/V-2023.12-SP1/compat/rocky9/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export MORFUZZ_REAL_VCS=${MORFUZZ_REAL_VCS:-$VCS_HOME/bin/vcs}
export MORFUZZ_INCLUDE=$includes
export VCS=$artifact/morfuzz/vcs
export PATH=$artifact/morfuzz:$PATH
export PYTHONDONTWRITEBYTECODE=1

build_bridge() {
    if [[ ! -s $bridge_obj || $bridge -nt $bridge_obj ]]; then
        printf 'Building DPI bridge object...\n'
        g++ -std=c++17 -D_GLIBCXX_USE_CXX11_ABI=0 \
            -I"$includes/cosim" -I"$includes/fesvr" -I"$includes/riscv" -I"$includes/softfloat" \
            -c "$bridge" -o "$bridge_obj"
    fi
}

build_shared_library() {
    if [[ -s $shared_lib && $shared_lib -nt $bridge ]]; then
        return
    fi
    printf 'Building hidden-symbol MorFuzz reference library...\n'
    local objects=$build_root/libobjects
    rm -rf -- "$objects"
    mkdir -p -- "$objects"
    (
        cd -- "$objects"
        for archive in libcosim libriscv libdisasm libsoftfloat libfesvr libfdt; do
            ar x "$library/$archive.a"
        done
        g++ -std=c++17 -fPIC -D_GLIBCXX_USE_CXX11_ABI=0 \
            -I"$includes/cosim" -I"$includes/fesvr" -I"$includes/riscv" -I"$includes/softfloat" \
            -c "$bridge" -o bridge-pic.o
        printf '{ global: morfuzz_*; local: *; };\n' > "$build_root/morfuzz.map"
        g++ -shared -Wl,--version-script="$build_root/morfuzz.map" \
            -o "$shared_lib" ./*.o -ldl -pthread -lz
    )
}

build_one() {
    local dut=$1
    local out=$build_root/$dut
    if [[ -f $out/build-ready ]]; then
        printf 'Using existing instrumented build for %s: %s\n' "$dut" "$out"
        return
    fi
    printf 'Building instrumented simv for %s...\n' "$dut"
    case "$dut" in
        genfull)
            build_bridge
            MORFUZZ_ADAPTER=$artifact/morfuzz/genfull.sv \
            MORFUZZ_BRIDGE_OBJ=$bridge_obj MORFUZZ_LIBS=$static_libs \
                bash "$workspace/dv/vcs/VexRiscv/run.sh" build "$out"
            ;;
        rocket)
            build_shared_library
            local spike_root=${SPIKE_ROOT:-}
            if [[ -z $spike_root ]]; then
                spike_root=$(dirname -- "$(dirname -- "$(command -v spike)")")
            fi
            ROCKET_TEST_ENV=${ROCKET_TEST_ENV:-$workspace/dv/out/builds/rocket/test-env} \
            ROCKET_VCS_RTL=${ROCKET_VCS_RTL:-$workspace/dv/out/builds/rocket/rtl} \
            SPIKE_ROOT=$spike_root \
            MORFUZZ_ADAPTER=$artifact/morfuzz/rocket.sv \
            MORFUZZ_SHARED_LIB=$shared_lib MORFUZZ_LIBS= \
                bash "$workspace/dv/vcs/rocket/run.sh" build "$out"
            ;;
        e603)
            build_bridge
            MORFUZZ_ADAPTER=$artifact/morfuzz/e603.sv \
            MORFUZZ_BRIDGE_OBJ=$bridge_obj MORFUZZ_LIBS=$static_libs \
                bash "$workspace/dv/vcs/e603/run.sh" build "$out"
            ;;
        c910)
            build_bridge
            MORFUZZ_ADAPTER=$artifact/morfuzz/c910.sv \
            MORFUZZ_BRIDGE_OBJ=$bridge_obj MORFUZZ_LIBS=$static_libs \
                bash "$workspace/dv/vcs/c910/run.sh" build "$out"
            ;;
    esac
}

run_genfull() {
    local round=$1 output=$2 template_id=$3 template_dir=$4 base_seed_id=$5
    local generator=$artifact/morfuzz/razzle-legacy
    local seed
    seed=$(make_seed genfull "$base_seed_id" "$template_id")
    local program=$template_dir/program
    mkdir -p -- "$template_dir"
    if [[ ! -f $template_dir/ready ]]; then
        mkdir -p -- "$program"
        (
            cd -- "$generator"
            PRECOV_GENFULL=1 PYTHONPATH=src:vendor \
                python3 src/Elf.py -i "$seed" -o "$program" -m
        ) > "$output/generate.log" 2>&1
        riscv64-unknown-elf-objcopy -O verilog --verilog-data-width=4 \
            --change-addresses=-0x80000000 "$program/fuzz_0" "$program/program.mem"
        touch "$template_dir/ready"
    fi
    cp -a -- "$program" "$output/program"
    local elf=$program/fuzz_0
    elf=$output/program/fuzz_0
    local start end
    start=$(nm -P "$elf" | awk '$1 == "_fuzz_main_loop_entry" { print $3 }')
    end=$(nm -P "$elf" | awk '$1 == "_fuzz_main_loop_exit" { print $3 }')
    (
        cd -- "$output"
        timeout --kill-after=10s "${MORFUZZ_ROUND_TIMEOUT:-180}s" \
            "$build_root/genfull/simv" -cm line+branch+cond+tgl+fsm \
            -cm_dir "$build_root/genfull/coverage.vdb" -cm_name "$test_name" \
            -cm_log /dev/null +image=program/program.mem +max_cycles=200000 \
            "+morfuzz_elf=$elf" +morfuzz_isa=rv32im_zicsr_zifencei \
            +morfuzz_pc_offset=0 +morfuzz_blind=1 +morfuzz_sync=1 \
            +morfuzz_strict_memory=1 \
            "+morfuzz_payload_start=$start" "+morfuzz_payload_end=$end" \
            +morfuzz_elf_start=80000000 +morfuzz_elf_end=80010000 \
            +morfuzz_mutate=1 +morfuzz_max_payload_insns=2000 \
            "+morfuzz_seed=$mutation_seed" > run.log 2>&1
    )
    python3 "$workspace/openc910/smart_run/vcs_coverage/index.py" capture \
        "$build_root/genfull/points.xz" "$build_root/genfull/coverage.vdb" \
        "$test_name" "$output/hits.bin"
    grep -E 'MORFUZZ (DONE|MISMATCH|SYNC ERROR)|GENFULL PASS|GENFULL TIMEOUT' "$output/run.log" > "$output/result" || true
}

run_rocket() (
    local output=$1 template_id=$2 template_dir=$3 base_seed_id=$4
    local generator=$artifact/morfuzz/razzle-legacy
    local build=$build_root/rocket
    local program=$template_dir/program
    local seed
    seed=$(make_seed rocket "$base_seed_id" "$template_id")
    if [[ ! -f $template_dir/ready ]]; then
        mkdir -p -- "$program"
        (
            cd -- "$generator"
            PRECOV_ROCKET=1 PYTHONPATH=src:vendor python3 src/Elf.py -i "$seed" -o "$program" -m
        ) > "$output/generate.log" 2>&1
        touch "$template_dir/ready"
    fi
    cp -a -- "$program" "$output/program"
    printf '%s\n' "$seed" > "$output/template-seed"
    local elf=$output/program/fuzz_0
    local symbols start end words elf_end
    symbols=$(nm -P "$elf")
    start=$(awk '$1 == "_fuzz_main_loop_entry" { print $3 }' <<< "$symbols")
    end=$(awk '$1 == "_precov_rocket_payload_end" { print $3 }' <<< "$symbols")
    words=$(python3 "$workspace/dv/vcs/rocket/preload.py" "$elf" "$output/program.mem")
    printf -v elf_end '%x' "$((0x80000000 + words * 8))"
    if [[ ! $start =~ ^[[:xdigit:]]+$ || ! $end =~ ^[[:xdigit:]]+$ ]] ||
        (( 16#$start < 0x80000000 || 16#$start >= 16#$end || 16#$end >= 16#$elf_end )); then
        printf 'Invalid Rocket Razzle payload bounds\n' >&2
        return 1
    fi
    local -a extra_args=()
    [[ ${MORFUZZ_TRACE:-0} == 1 ]] && extra_args+=(+morfuzz_trace)
    local run_lock
    exec {run_lock}>"$build/.run.lock"
    flock "$run_lock"
    local sim_status=0
    (
        cd -- "$output"
        PRECOV_ROCKET_IMAGE_WORDS=$words timeout --kill-after=10s "${MORFUZZ_ROUND_TIMEOUT:-180}s" \
            "$build/simv" +permissive -cm line+branch+cond+tgl+fsm \
            -cm_dir "$build/coverage.vdb" -cm_name "$test_name" -cm_log /dev/null \
            +vcs+initreg+0 +ntb_random_seed=1 +rocket_image=program.mem \
            "+rocket_words=$words" "+max-cycles=${ROCKET_VCS_MAX_CYCLES:-200000}" \
            "+morfuzz_elf=$elf" +morfuzz_isa=rv64im_zicsr_zifencei \
            +morfuzz_blind=1 +morfuzz_sync=1 \
            "+morfuzz_payload_start=$start" "+morfuzz_payload_end=$end" \
            +morfuzz_elf_start=80000000 "+morfuzz_elf_end=$elf_end" \
            "+morfuzz_mutate=$mutate" "+morfuzz_seed=$mutation_seed" \
            "+morfuzz_max_payload_insns=${MORFUZZ_MAX_INSNS:-2000}" \
            "${extra_args[@]}" +permissive-off "$elf"
    ) > "$output/run.log" 2>&1 </dev/null || sim_status=$?
    rg 'MORFUZZ (DONE|MISMATCH|SYNC ERROR|EXPECT ERROR|WRITEBACK ERROR)|PASSED|Test exited|Cycle limit exceeded' \
        "$output/run.log" > "$output/result" || true
    if (( sim_status != 0 )); then
        printf 'FAILED simv exit=%s\n' "$sim_status" >> "$output/result"
        return
    fi
    python3 "$workspace/openc910/smart_run/vcs_coverage/index.py" capture \
        "$build/points.xz" "$build/coverage.vdb" "$test_name" "$output/hits.bin"
)

make_seed() {
    local kind=$1 base_seed_id=$2 template_id=$3
    python3 - "$kind" "$base_seed_id" "$template_id" <<'PY'
import random
import sys
kind = sys.argv[1]
base_seed_id = int(sys.argv[2])
template_id = int(sys.argv[3])
stride = 1 if kind == "genfull" else 131
random.seed(0x5eed0000 + base_seed_id * stride)
seed = random.getrandbits(128)
if kind == "genfull":
    seed &= ~(1 << 63)
    seed &= ~(1 << 60)
    seed &= ~(1 << 58)
    seed &= ~(1 << 57)
    seed &= ~(1 << 56)
    seed &= ~(1 << 55)
    seed &= ~(1 << 54)
    seed |= (1 << 59)
    seed |= (3 << 61)
else:
    seed |= 1 << 63
    seed |= 3 << 61
    seed &= ~(1 << 60)
    seed |= 1 << 59
if kind in ("e603", "rocket"):
    seed &= ~(1 << 58)
    seed &= ~(1 << 57)
    seed &= ~(1 << 56)
    seed &= ~(1 << 55)
elif kind == "c910":
    seed |= 1 << 58
    seed &= ~(1 << 57)
    seed &= ~(1 << 56)
    seed &= ~(1 << 55)
seed &= ~(1 << 54)
if template_id != base_seed_id:
    random.seed(0x5eed5000 + template_id)
    seed = (seed & ((1 << 112) - 1)) | (random.getrandbits(16) << 112)
print(f"0x{seed:032x}")
PY
}

run_e603() {
    local round=$1 output=$2 template_id=$3 template_dir=$4 base_seed_id=$5
    local generator=$artifact/morfuzz/razzle-legacy
    local seed program elf start end elf_start
    local max_insns=${MORFUZZ_MAX_INSNS:-2000}
    local blind=${MORFUZZ_BLIND:-0}
    local extra_args=()
    [[ ${MORFUZZ_TRACE:-0} == 1 ]] && extra_args+=(+morfuzz_trace)
    seed=$(make_seed e603 "$base_seed_id" "$template_id")
    program=$template_dir/program
    mkdir -p -- "$template_dir"
    if [[ ! -f $template_dir/ready ]]; then
        mkdir -p -- "$program"
        (
            cd -- "$generator"
            PRECOV_E603=1 PYTHONPATH=src:vendor \
                python3 src/Elf.py -i "$seed" -o "$program" -m
        ) > "$output/generate.log" 2>&1
        touch "$template_dir/ready"
    fi
    cp -a -- "$program" "$output/program"
    elf=$program/fuzz_0
    start=$(nm -P "$elf" | awk '$1 == "_fuzz_main_loop_entry" { print $3 }')
    end=$(nm -P "$elf" | awk '$1 == "_fuzz_main_loop_exit" { print $3 }')
    elf_start=$(nm -P "$elf" | awk '$1 == "_start" { print $3 }')
    (
        cd -- "$output"
        timeout --kill-after=10s "${MORFUZZ_ROUND_TIMEOUT:-180}s" \
            "$build_root/e603/simv" -cm line+branch+cond+tgl+fsm \
            -cm_dir "$build_root/e603/coverage.vdb" -cm_name "$test_name" \
            -cm_log /dev/null +TESTCASE="$elf" +timeout=50000000 \
            "+morfuzz_elf=$elf" +morfuzz_isa=rv64im_zicsr_zifencei \
            +morfuzz_pc_offset=0 "+morfuzz_blind=$blind" +morfuzz_sync=1 \
            "+morfuzz_payload_start=$start" "+morfuzz_payload_end=$end" \
            "+morfuzz_elf_start=$elf_start" "+morfuzz_elf_end=$end" \
            "+morfuzz_mutate=$mutate" "+morfuzz_max_payload_insns=$max_insns" \
            "+morfuzz_check_write=${MORFUZZ_CHECK_WRITE:-0}" \
            "+morfuzz_seed=$mutation_seed" "${extra_args[@]}" > run.log 2>&1
    ) || true
    local e603_index=$workspace/e603_hbird/vsim/vcs_coverage/index.py
    if [[ ! -s $build_root/e603/points.xz ]]; then
        python3 "$e603_index" index "$build_root/e603/coverage.vdb" \
            "$build_root/e603/points.xz" --simv "$build_root/e603/simv" \
            --test "$test_name"
    fi
    python3 "$e603_index" capture "$build_root/e603/points.xz" \
        "$build_root/e603/coverage.vdb" "$test_name" "$output/hits.bin"
    grep -E 'MORFUZZ (DONE|MISMATCH|SYNC ERROR)|TEST_PASS|TEST_FAIL|Time Out' \
        "$output/run.log" > "$output/result" 2>/dev/null || true
}

run_c910() {
    local round=$1 output=$2 template_id=$3 template_dir=$4 base_seed_id=$5
    local dut=$workspace/openc910
    local tool=${TOOL_EXTENSION:-}
    [[ -d $tool ]] || tool=$dut/tools/xuantie-gnu/bin
    local generator=$artifact/morfuzz/razzle-legacy
    local seed program elf start end elf_start
    local extra_args=()
    local max_insns=${MORFUZZ_MAX_INSNS:-2000}
    [[ ${MORFUZZ_TRACE:-0} == 1 ]] && extra_args+=(+morfuzz_trace)
    seed=$(make_seed c910 "$base_seed_id" "$template_id")
    program=$template_dir/program
    mkdir -p -- "$template_dir"
    if [[ ! -f $template_dir/ready ]]; then
        mkdir -p -- "$program"
        (
            cd -- "$generator"
            PRECOV_C910=1 PYTHONPATH=src:vendor \
                python3 src/Elf.py -i "$seed" -o "$program" -m
        ) > "$output/generate.log" 2>&1
        touch "$template_dir/ready"
    fi
    cp -a -- "$program" "$output/program"
    elf=$program/fuzz_0
    "$tool/riscv64-unknown-elf-objcopy" -O srec -j .text -j .rodata \
        "$elf" "$output/inst.hex"
    "$tool/riscv64-unknown-elf-objcopy" -O srec -j .data \
        "$elf" "$output/data.hex"
    python3 "$artifact/scripts/srec2pat.py" "$output/inst.hex" "$output/inst.pat" \
        --trampoline 0x4000
    python3 "$artifact/scripts/srec2pat.py" "$output/data.hex" "$output/data.pat" \
        --origin 0x40000
    start=$(nm -P "$elf" | awk '$1 == "_fuzz_main_loop_entry" { print $3 }')
    end=$(nm -P "$elf" | awk '$1 == "_fuzz_main_loop_exit" { print $3 }')
    elf_start=$(nm -P "$elf" | awk '$1 == "_start" { print $3 }')
    (
        cd -- "$output"
        rm -f run_case.report
        timeout --kill-after=10s "${MORFUZZ_ROUND_TIMEOUT:-180}s" \
            "$build_root/c910/simv" -cm line+branch+cond+tgl+fsm \
            -cm_dir "$build_root/c910/coverage.vdb" -cm_name "$test_name" \
            -cm_log /dev/null \
            "+morfuzz_elf=$elf" +morfuzz_isa=rv64ima_zicsr_zifencei \
            +morfuzz_pc_offset=0 +morfuzz_boot=4000 \
            +morfuzz_blind=1 +morfuzz_sync=1 \
            "+morfuzz_payload_start=$start" "+morfuzz_payload_end=$end" \
            "+morfuzz_elf_start=$elf_start" "+morfuzz_elf_end=$end" \
            "+morfuzz_mutate=$mutate" "+morfuzz_max_payload_insns=$max_insns" \
            "+morfuzz_seed=$mutation_seed" "${extra_args[@]}" > run.log 2>&1
    ) || true
    python3 "$dut/smart_run/vcs_coverage/index.py" capture \
        "$build_root/c910/points.xz" "$build_root/c910/coverage.vdb" \
        "$test_name" "$output/hits.bin"
    [[ -f $output/run_case.report ]] && cat -- "$output/run_case.report" >> "$output/run.log"
    grep -E 'MORFUZZ (DONE|MISMATCH|SYNC ERROR)|check board|WDATA|TEST PASS|TEST FAIL|Error|Fatal' \
        "$output/run.log" > "$output/result" 2>/dev/null || true
}

for dut in "${targets[@]}"; do
    build_one "$dut"
done

mkdir -p -- "$build_root/results"
summary=$build_root/results/$(date +%Y%m%d-%H%M%S)
mkdir -p -- "$summary"
campaign_id=$(date +%Y%m%d%H%M%S%N)
mutation_seed_base=${MORFUZZ_SEED_BASE:-$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')}
printf 'dut\tround\ttemplate\tmutation_seed\tnew_coverage\ttotal_coverage\tfinding\tbudget_before_feedback\tbudget_after_feedback\tdecision\n' \
    > "$summary/coverage-feedback.tsv"
status=0
for dut in "${targets[@]}"; do
    template_id=0
    base_seed_id=0
    round_current=0
    left_round=5
    elf_cov=0
    prev_elf_cov=0
    for ((round = 1; round <= rounds; round++)); do
        if [[ ( $dut == c910 || $dut == rocket ) && ${MORFUZZ_FRESH_TEMPLATE_EACH_ROUND:-0} == 1 ]]; then
            template_id=$((round - 1))
            base_seed_id=$template_id
        fi
        output=$summary/$dut-$round
        used_template_id=$template_id
        template_dir=$summary/templates/$dut/template-$used_template_id
        test_name=mf${campaign_id}_${dut}_${round}
        mutation_seed=$((mutation_seed_base + round))
        budget_before=$left_round
        mkdir -p -- "$output"
        case "$dut" in
            genfull) run_genfull "$round" "$output" "$template_id" "$template_dir" "$base_seed_id" ;;
            rocket) run_rocket "$output" "$template_id" "$template_dir" "$base_seed_id" ;;
            e603) run_e603 "$round" "$output" "$template_id" "$template_dir" "$base_seed_id" ;;
            c910) run_c910 "$round" "$output" "$template_id" "$template_dir" "$base_seed_id" ;;
        esac
        result=$(sed 's/\x1b\[[0-9;]*m//g' "$output/result" 2>/dev/null | tr '\n' ' ')
        if [[ -z $result ]]; then
            printf '%-8s round %-3d NO RESULT\n' "$dut" "$round"
            status=1
            break
        elif grep -qE 'FAILED|Time Out|TEST_FAIL|TIMEOUT|Error|Fatal' \
                <(printf '%s\n' "$result"); then
            printf '%-8s round %-3d RUN FAILURE: %s\n' "$dut" "$round" "$result"
            status=1
            break
        else
            finding=0
            if grep -qE 'MISMATCH|SYNC ERROR|EXPECT ERROR|WRITEBACK ERROR|check board|WDATA' <(printf '%s\n' "$result"); then
                finding=1
                printf '%-8s round %-3d FINDING: %s\n' "$dut" "$round" "$result"
            fi
            local_hits=$output/hits.bin
            if [[ ! -s $local_hits ]]; then
                printf '%-8s round %-3d MISSING COVERAGE BITMAP\n' "$dut" "$round"
                status=1
                break
            fi
            feedback=$(python3 "$feedback_tool" "$local_hits" \
                "$summary/feedback/$dut/covered.bin") || {
                    printf '%-8s round %-3d COVERAGE FEEDBACK ERROR\n' "$dut" "$round"
                    status=1
                    break
                }
            read -r new_coverage total_coverage <<< "$feedback"
            elf_cov=$((elf_cov + new_coverage))
            if (( total_coverage < 1000000 )); then
                if (( new_coverage < 100 )); then
                    left_round=$((left_round - 2))
                elif (( new_coverage < 500 )); then
                    left_round=$((left_round - 1))
                elif (( new_coverage >= 1000 )); then
                    left_round=$((left_round + new_coverage / 1000))
                fi
            else
                left_round=$((left_round + new_coverage / 1000))
                if (( prev_elf_cov < 100 && new_coverage > 0 )); then
                    left_round=$((left_round + 1))
                fi
            fi
            budget_after=$left_round
            run_success=0
            if grep -qE 'MORFUZZ DONE|GENFULL PASS|\*\*\* PASSED|TEST_PASS|TEST PASS' \
                <(printf '%s\n' "$result"); then
                run_success=1
            fi
            if (( run_success && left_round > 0 )); then
                decision=reuse
                round_current=$((round_current + 1))
                left_round=$((left_round - 1))
            else
                if (( run_success )); then
                    decision=replace
                else
                    decision=replace_after_failure
                fi
                template_id=$((template_id + 1))
                if (( round_current <= 10 )); then
                    base_seed_id=$template_id
                fi
                prev_elf_cov=$elf_cov
                elf_cov=0
                round_current=0
                left_round=5
            fi
            if [[ ( $dut == c910 || $dut == rocket ) && ${MORFUZZ_FRESH_TEMPLATE_EACH_ROUND:-0} == 1 ]]; then
                decision=fresh_template_next
                template_id=$((used_template_id + 1))
                base_seed_id=$template_id
                round_current=0
                left_round=5
                elf_cov=0
            fi
            printf '%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%s\n' "$dut" "$round" \
                "$used_template_id" \
                "$mutation_seed" \
                "$new_coverage" "$total_coverage" "$finding" \
                "$budget_before" "$budget_after" "$decision" \
                >> "$summary/coverage-feedback.tsv"
            printf '%-8s round %-3d template=%-3d new=%-5d total=%-5d budget=%-4d->%-4d next=%s\n' \
                "$dut" "$round" "$used_template_id" \
                "$new_coverage" "$total_coverage" \
                "$budget_before" "$budget_after" "$decision"
        fi
    done
done
printf 'Logs and coverage decisions: %s\n' "$summary"
exit "$status"
