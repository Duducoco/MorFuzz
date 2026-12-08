"""PreCov-enhanced (L1 template screening + optional L2 adaptive replace) and matched vanilla MorFuzz runner."""

import argparse
from concurrent.futures import ProcessPoolExecutor
import csv
import fcntl
import json
import os
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys
from time import perf_counter
from uuid import uuid4

ARTIFACT = Path(__file__).resolve().parents[1]
WORKSPACE = ARTIFACT.parents[1]
RAZZLE_DIR = ARTIFACT / "morfuzz/razzle-legacy"
FEEDBACK_TOOL = ARTIFACT / "scripts/coverage-feedback.py"
SREC2PAT = ARTIFACT / "scripts/srec2pat.py"

DUT_MAP = {
    "genfull": "VexRiscv",
    "VexRiscv": "VexRiscv",
    "rocket": "rocket",
    "e603": "e603",
    "c910": "c910",
}
TARGET_MAP = {
    "VexRiscv": "genfull",
    "genfull": "genfull",
    "rocket": "rocket",
    "e603": "e603",
    "c910": "c910",
}


def make_razzle_seed(kind: str, base_seed_id: int, template_id: int) -> str:
    stride = 1 if kind == "genfull" else 131
    rng = random.Random(0x5EED0000 + base_seed_id * stride)
    seed = rng.getrandbits(128)
    if kind == "genfull":
        for bit in (63, 60, 58, 57, 56, 55, 54):
            seed &= ~(1 << bit)
        seed |= 1 << 59
        seed |= 3 << 61
    else:
        seed |= 1 << 63
        seed |= 3 << 61
        seed &= ~(1 << 60)
        seed |= 1 << 59
    if kind in ("e603", "rocket"):
        for bit in (58, 57, 56, 55):
            seed &= ~(1 << bit)
    elif kind == "c910":
        seed |= 1 << 58
        for bit in (57, 56, 55):
            seed &= ~(1 << bit)
    seed &= ~(1 << 54)
    if template_id != base_seed_id:
        rng2 = random.Random(0x5EED5000 + template_id)
        seed = (seed & ((1 << 112) - 1)) | (rng2.getrandbits(16) << 112)
    return f"0x{seed:032x}"


def _generate_template_worker(task):
    """Generate one Razzle static template (.S + ELF + program.mem if genfull) without running VCS."""
    kind, template_id, base_seed_id, template_dir_str = task
    template_dir = Path(template_dir_str)
    program = template_dir / "program"
    ready = template_dir / "ready"
    seed = make_razzle_seed(kind, base_seed_id, template_id)
    started = perf_counter()
    if not ready.is_file():
        if program.exists():
            shutil.rmtree(program)
        program.mkdir(parents=True, exist_ok=True)
        env = os.environ.copy()
        env["PYTHONPATH"] = "src:vendor"
        flag_map = {
            "genfull": "PRECOV_GENFULL",
            "rocket": "PRECOV_ROCKET",
            "e603": "PRECOV_E603",
            "c910": "PRECOV_C910",
        }
        env[flag_map[kind]] = "1"
        gen_log = template_dir / "generate.log"
        with gen_log.open("w", encoding="utf-8") as stream:
            subprocess.run(
                [shutil.which("python3") or sys.executable, "src/Elf.py", "-i", seed, "-o", str(program), "-m"],
                cwd=RAZZLE_DIR,
                env=env,
                stdout=stream,
                stderr=subprocess.STDOUT,
                check=True,
            )
        if kind == "genfull":
            subprocess.run(
                [
                    "riscv64-unknown-elf-objcopy",
                    "-O",
                    "verilog",
                    "--verilog-data-width=4",
                    "--change-addresses=-0x80000000",
                    str(program / "fuzz_0"),
                    str(program / "program.mem"),
                ],
                check=True,
            )
        ready.write_text(f"{seed}\n", encoding="utf-8")
    return {
        "case_id": f"tpl-{template_id}",
        "template_id": template_id,
        "base_seed_id": base_seed_id,
        "seed": seed,
        "template_dir": str(template_dir),
        "asm_path": str((program / "fuzz_0.S").resolve()),
        "gen_seconds": perf_counter() - started,
    }


def _nm_symbols(elf: Path) -> dict[str, str]:
    out = subprocess.check_output(["nm", "-P", str(elf)], text=True)
    syms = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3:
            syms[parts[0]] = parts[2]
    return syms


def _run_sim_round(
    kind: str,
    build_dir: Path,
    output: Path,
    template_dir: Path,
    template_seed: str,
    test_name: str,
    mutation_seed: int,
    *,
    mutate: int,
    max_insns: int,
    simv_wall_seconds: int,
    receipts_script: Path,
    env: dict,
):
    output.mkdir(parents=True, exist_ok=True)
    prog_dst = output / "program"
    if prog_dst.exists():
        shutil.rmtree(prog_dst)
    shutil.copytree(template_dir / "program", prog_dst)
    (output / "template-seed").write_text(f"{template_seed}\n", encoding="utf-8")
    elf = prog_dst / "fuzz_0"
    syms = _nm_symbols(elf)

    sim_env = env.copy()
    sim_env["PRECOV_SIMV_WALL_SECONDS"] = str(simv_wall_seconds)
    sim_cmd = [sys.executable, str(receipts_script), "measure", str(output)]

    if kind == "genfull":
        start = syms["_fuzz_main_loop_entry"]
        end = syms["_fuzz_main_loop_exit"]
        sim_cmd.extend([
            str(build_dir / "simv"),
            "-cm", "line+branch+cond+tgl+fsm",
            "-cm_dir", str(build_dir / "coverage.vdb"),
            "-cm_name", test_name,
            "-cm_log", "/dev/null",
            "+image=program/program.mem",
            "+max_cycles=200000",
            f"+morfuzz_elf={elf}",
            "+morfuzz_isa=rv32im_zicsr_zifencei",
            "+morfuzz_pc_offset=0",
            "+morfuzz_blind=1",
            "+morfuzz_sync=1",
            "+morfuzz_strict_memory=1",
            f"+morfuzz_payload_start={start}",
            f"+morfuzz_payload_end={end}",
            "+morfuzz_elf_start=80000000",
            "+morfuzz_elf_end=80010000",
            f"+morfuzz_mutate={mutate}",
            f"+morfuzz_max_payload_insns={max_insns}",
            f"+morfuzz_seed={mutation_seed}",
        ])
        index_script = WORKSPACE / "openc910/smart_run/vcs_coverage/index.py"
        result_pat = re.compile(r"MORFUZZ (DONE|MISMATCH|SYNC ERROR)|GENFULL PASS|GENFULL TIMEOUT")
    elif kind == "rocket":
        start = syms["_fuzz_main_loop_entry"]
        end = syms["_precov_rocket_payload_end"]
        words = int(
            subprocess.check_output(
                [sys.executable, str(WORKSPACE / "dv/vcs/rocket/preload.py"), str(elf), str(output / "program.mem")],
                text=True,
            ).strip()
        )
        elf_end = f"{0x80000000 + words * 8:x}"
        sim_env["PRECOV_ROCKET_IMAGE_WORDS"] = str(words)
        sim_cmd.extend([
            str(build_dir / "simv"),
            "+permissive",
            "-cm", "line+branch+cond+tgl+fsm",
            "-cm_dir", str(build_dir / "coverage.vdb"),
            "-cm_name", test_name,
            "-cm_log", "/dev/null",
            "+vcs+initreg+0",
            "+ntb_random_seed=1",
            "+rocket_image=program.mem",
            f"+rocket_words={words}",
            f"+max-cycles={os.environ.get('ROCKET_VCS_MAX_CYCLES', '200000')}",
            f"+morfuzz_elf={elf}",
            "+morfuzz_isa=rv64im_zicsr_zifencei",
            "+morfuzz_blind=1",
            "+morfuzz_sync=1",
            f"+morfuzz_payload_start={start}",
            f"+morfuzz_payload_end={end}",
            "+morfuzz_elf_start=80000000",
            f"+morfuzz_elf_end={elf_end}",
            f"+morfuzz_mutate={mutate}",
            f"+morfuzz_seed={mutation_seed}",
            f"+morfuzz_max_payload_insns={max_insns}",
            "+permissive-off",
            str(elf),
        ])
        index_script = WORKSPACE / "openc910/smart_run/vcs_coverage/index.py"
        result_pat = re.compile(
            r"MORFUZZ (DONE|MISMATCH|SYNC ERROR|EXPECT ERROR|WRITEBACK ERROR)|PASSED|Test exited|Cycle limit exceeded"
        )
    elif kind == "e603":
        start = syms["_fuzz_main_loop_entry"]
        end = syms["_fuzz_main_loop_exit"]
        elf_start = syms["_start"]
        sim_cmd.extend([
            str(build_dir / "simv"),
            "-cm", "line+branch+cond+tgl+fsm",
            "-cm_dir", str(build_dir / "coverage.vdb"),
            "-cm_name", test_name,
            "-cm_log", "/dev/null",
            f"+TESTCASE={elf}",
            "+timeout=50000000",
            f"+morfuzz_elf={elf}",
            "+morfuzz_isa=rv64im_zicsr_zifencei",
            "+morfuzz_pc_offset=0",
            "+morfuzz_blind=0",
            "+morfuzz_sync=1",
            f"+morfuzz_payload_start={start}",
            f"+morfuzz_payload_end={end}",
            f"+morfuzz_elf_start={elf_start}",
            f"+morfuzz_elf_end={end}",
            f"+morfuzz_mutate={mutate}",
            f"+morfuzz_max_payload_insns={max_insns}",
            "+morfuzz_check_write=0",
            f"+morfuzz_seed={mutation_seed}",
        ])
        index_script = WORKSPACE / "e603_hbird/vsim/vcs_coverage/index.py"
        result_pat = re.compile(r"MORFUZZ (DONE|MISMATCH|SYNC ERROR)|TEST_PASS|TEST_FAIL|Time Out")
    elif kind == "c910":
        tool = Path(os.environ.get("TOOL_EXTENSION", ""))
        if not tool.is_dir():
            tool = WORKSPACE / "openc910/tools/xuantie-gnu/bin"
        subprocess.run([str(tool / "riscv64-unknown-elf-objcopy"), "-O", "srec", "-j", ".text", "-j", ".rodata",
                        str(elf), str(output / "inst.hex")], check=True)
        subprocess.run([str(tool / "riscv64-unknown-elf-objcopy"), "-O", "srec", "-j", ".data",
                        str(elf), str(output / "data.hex")], check=True)
        subprocess.run([sys.executable, str(SREC2PAT), str(output / "inst.hex"), str(output / "inst.pat"),
                        "--trampoline", "0x4000"], check=True)
        subprocess.run([sys.executable, str(SREC2PAT), str(output / "data.hex"), str(output / "data.pat"),
                        "--origin", "0x40000"], check=True)
        start = syms["_fuzz_main_loop_entry"]
        end = syms["_fuzz_main_loop_exit"]
        elf_start = syms["_start"]
        sim_cmd.extend([
            str(build_dir / "simv"),
            "-cm", "line+branch+cond+tgl+fsm",
            "-cm_dir", str(build_dir / "coverage.vdb"),
            "-cm_name", test_name,
            "-cm_log", "/dev/null",
            f"+morfuzz_elf={elf}",
            "+morfuzz_isa=rv64ima_zicsr_zifencei",
            "+morfuzz_pc_offset=0",
            "+morfuzz_boot=4000",
            "+morfuzz_blind=1",
            "+morfuzz_sync=1",
            f"+morfuzz_payload_start={start}",
            f"+morfuzz_payload_end={end}",
            f"+morfuzz_elf_start={elf_start}",
            f"+morfuzz_elf_end={end}",
            f"+morfuzz_mutate={mutate}",
            f"+morfuzz_max_payload_insns={max_insns}",
            f"+morfuzz_seed={mutation_seed}",
        ])
        index_script = WORKSPACE / "openc910/smart_run/vcs_coverage/index.py"
        result_pat = re.compile(r"MORFUZZ (DONE|MISMATCH|SYNC ERROR)|check board|WDATA|TEST PASS|TEST FAIL|Error|Fatal")
    else:
        raise ValueError(f"Unsupported MorFuzz kind: {kind}")

    lock_path = build_dir / ".run.lock"
    with lock_path.open("a") as lock_file:
        if kind == "rocket":
            fcntl.flock(lock_file, fcntl.LOCK_EX)
        with (output / "run.log").open("w", encoding="utf-8") as log_stream:
            proc = subprocess.run(
                sim_cmd,
                cwd=output,
                env=sim_env,
                stdin=subprocess.DEVNULL,
                stdout=log_stream,
                stderr=subprocess.STDOUT,
            )

    if kind == "c910" and (output / "run_case.report").is_file():
        with (output / "run.log").open("a", encoding="utf-8") as log_stream:
            log_stream.write((output / "run_case.report").read_text(errors="replace"))

    run_text = (output / "run.log").read_text(errors="replace")
    matched = [line for line in run_text.splitlines() if result_pat.search(line)]
    if proc.returncode != 0:
        matched.append(f"FAILED simv exit={proc.returncode}")
    result_str = " ".join(re.sub(r"\x1b\[[0-9;]*m", "", line) for line in matched)
    (output / "result").write_text("\n".join(matched) + "\n", encoding="utf-8")

    hits_path = output / "hits.bin"
    if proc.returncode == 0:
        cache_args = ["--cache", str(build_dir / ".capture-index.json")] if sim_env.get("PRECOV_VCS_CAPTURE_CACHE", "1") == "1" else []
        subprocess.run(
            [sys.executable, str(index_script), "capture", str(build_dir / "points.xz"),
             str(build_dir / "coverage.vdb"), test_name, str(hits_path), *cache_args],
            env=sim_env,
            check=True,
        )

    passed = (
        hits_path.is_file()
        and hits_path.stat().st_size > 0
        and bool(re.search(r"MORFUZZ DONE|GENFULL PASS|\*\*\* PASSED|TEST_PASS|TEST PASS", result_str))
        and not bool(
            re.search(
                r"MISMATCH|SYNC ERROR|EXPECT ERROR|WRITEBACK ERROR|FAILED|TEST_FAIL|TEST FAIL|TIMEOUT|Time Out|check board|WDATA",
                result_str,
            )
        )
    )
    finding = int(bool(re.search(r"MISMATCH|SYNC ERROR|EXPECT ERROR|WRITEBACK ERROR|check board|WDATA", result_str)))
    return passed, finding, result_str, hits_path if hits_path.is_file() else None


def run_campaign(args):
    dut_id = DUT_MAP[args.dut]
    kind = TARGET_MAP[args.dut]
    method = "morfuzz_precov" if args.precov_advisor else "morfuzz"
    exp_root = args.experiment_root.resolve(strict=True)
    run_root = exp_root / "runs" / dut_id / method / f"seed-{args.campaign_seed}"
    native_dir = run_root / "native"
    native_dir.mkdir(parents=True, exist_ok=True)
    templates_root = native_dir / "templates" / kind
    templates_root.mkdir(parents=True, exist_ok=True)

    build_dir = args.reuse_build_dir.resolve(strict=True)
    if not (build_dir / "simv").is_file() or not (build_dir / "points.xz").is_file():
        raise ValueError(f"Incomplete MorFuzz build dir: {build_dir}")

    env = os.environ.copy()
    vcs_home = env.get("VCS_HOME")
    if not vcs_home and shutil.which("vcs"):
        vcs_home = str(Path(shutil.which("vcs")).resolve().parents[1])
        env["VCS_HOME"] = vcs_home
    if vcs_home:
        compat_dirs = [str(p) for p in (Path(vcs_home) / "linux64/lib", *Path(vcs_home).glob("compat/*/lib64")) if p.is_dir()]
        if compat_dirs:
            joined = ":".join(compat_dirs)
            env["LD_LIBRARY_PATH"] = f"{joined}:{env['LD_LIBRARY_PATH']}" if env.get("LD_LIBRARY_PATH") else joined
    env["PRECOV_CONVERGENCE"] = "1"
    env["PRECOV_VCS_CAPTURE_CACHE"] = "1"
    env["PYTHONDONTWRITEBYTECODE"] = "1"

    sys.path.insert(0, str(WORKSPACE / "dv/convergence"))
    import advisor_client
    import layout
    import receipt as receipts

    layout.register(exp_root, method, build_dir / "points.xz", run_root, dut=dut_id)
    receipts.resume_clock(run_root) if (run_root / "workload.json").exists() else receipts.clock(run_root)
    receipts_script = WORKSPACE / "dv/convergence/receipt.py"

    feedback_log = native_dir / "coverage-feedback.tsv"
    if not feedback_log.exists():
        feedback_log.write_text(
            "dut\tround\ttemplate\tmutation_seed\tnew_coverage\ttotal_coverage\tfinding\t"
            "budget_before_feedback\tbudget_after_feedback\tdecision\n",
            encoding="utf-8",
        )

    state_file = native_dir / "campaign-state.json"
    if state_file.is_file():
        state = receipts.read(state_file)
    else:
        state = {
            "round": 0,
            "next_template_id": args.template_offset,
            "current_template": None,
            "base_seed_id": args.template_offset,
            "round_current": 0,
            "left_round": 5,
            "elf_cov": 0,
            "prev_elf_cov": 0,
            "low_gain_streak": 0,
            "templates_meta": {},
            "timing": {
                "gen_wall_seconds": 0.0,
                "register_seconds": 0.0,
                "propose_seconds": 0.0,
                "vcs_wall_seconds": 0.0,
                "observe_seconds": 0.0,
                "generated_templates": 0,
                "used_templates": 0,
                "excluded_templates": 0,
                "l2_early_replaces": 0,
            },
        }

    if state["round"] >= args.budget:
        print(f"{dut_id} {method}: already reached budget {args.budget}", flush=True)
        return 0

    advisor_ctx = None
    if args.precov_advisor:
        use_root = args.use_root_target or (dut_id == "VexRiscv")
        active_limit = args.active_limit if args.active_limit is not None else (1 if use_root else 3)
        advisor_ctx = advisor_client.AdvisorClient(
            dut=dut_id,
            state_dir=native_dir / "advisor-state",
            budget=args.budget,
            corpus=args.corpus,
            checkpoint=args.checkpoint,
            source_points=build_dir / "points.xz",
            source_method=method,
            device=args.device,
            graph_workers=args.graph_workers,
            use_root_target=use_root,
            active_limit=active_limit,
            rotation_window=args.rotation_window,
            reference_limit=args.reference_limit,
            entropy_weight=args.entropy_weight,
            stderr_log=native_dir / "advisor.stderr.log",
        )

    gen_pool = ProcessPoolExecutor(max_workers=max(1, args.gen_workers)) if args.precov_advisor else None
    campaign_tag = uuid4().hex[:10]
    covered_bin = native_dir / "feedback" / kind / "covered.bin"
    covered_bin.parent.mkdir(parents=True, exist_ok=True)
    timing = state["timing"]

    def acquire_new_template(is_reshuffle: bool):
        """Return template metadata dict for next template (L1 PreCov pool screening or vanilla single)."""
        if advisor_ctx is None:
            tid = state["next_template_id"]
            state["next_template_id"] += 1
            base_id = state["base_seed_id"] if is_reshuffle else tid
            if not is_reshuffle:
                state["base_seed_id"] = tid
            t0 = perf_counter()
            meta = _generate_template_worker((kind, tid, base_id, str(templates_root / f"template-{tid}")))
            timing["gen_wall_seconds"] += perf_counter() - t0
            timing["generated_templates"] += 1
            timing["used_templates"] += 1
            state["templates_meta"][meta["case_id"]] = meta
            return meta

        # L1: generate a batch of M candidate static templates and let PreCov pick the best
        batch_tids = list(range(state["next_template_id"], state["next_template_id"] + args.template_pool))
        state["next_template_id"] += args.template_pool
        tasks = [
            (kind, tid, tid, str(templates_root / f"template-{tid}"))
            for tid in batch_tids
        ]
        t0 = perf_counter()
        records = list(gen_pool.map(_generate_template_worker, tasks))
        timing["gen_wall_seconds"] += perf_counter() - t0
        timing["generated_templates"] += len(records)

        reg_payload = []
        for rec in records:
            state["templates_meta"][rec["case_id"]] = rec
            reg_payload.append({
                "case_id": rec["case_id"],
                "asm_path": rec["asm_path"],
                "family": "morfuzz",
                "preprocess": "morfuzz_expand",
            })
        t0 = perf_counter()
        reg_resp = advisor_ctx.register(reg_payload)
        timing["register_seconds"] += perf_counter() - t0
        timing["excluded_templates"] += len(reg_resp["excluded"])

        t0 = perf_counter()
        dec = advisor_ctx.propose()
        timing["propose_seconds"] += perf_counter() - t0
        if "stop" in dec:
            return None
        chosen = state["templates_meta"][dec["case_id"]]
        state["base_seed_id"] = chosen["template_id"]
        timing["used_templates"] += 1
        return chosen

    try:
        for rnd in range(state["round"] + 1, args.budget + 1):
            is_fresh_template = state["current_template"] is None
            if is_fresh_template:
                tpl = acquire_new_template(is_reshuffle=(state["round_current"] > 10))
                if tpl is None:
                    print(f"{dut_id} {method}: advisor stop at round {rnd}", flush=True)
                    break
                state["current_template"] = tpl
                state["pending_advisor_case"] = tpl["case_id"] if advisor_ctx is not None else None
            else:
                tpl = state["current_template"]

            mutation_seed = args.mutation_seed_base + rnd
            budget_before = state["left_round"]
            out_dir = native_dir / f"{kind}-{rnd}"
            if out_dir.exists():
                out_dir = native_dir / f"{kind}-{rnd}-retry-{uuid4().hex[:8]}"
            test_name = f"mf{campaign_tag}_{kind}_{rnd}"

            receipt_path = receipts.start(run_root, out_dir, f"round-{rnd}", mutation_seed)
            t0 = perf_counter()
            passed, finding, result_str, hits_path = _run_sim_round(
                kind,
                build_dir,
                out_dir,
                Path(tpl["template_dir"]),
                tpl["seed"],
                test_name,
                mutation_seed,
                mutate=args.mutate,
                max_insns=args.max_insns,
                simv_wall_seconds=args.simv_wall_seconds,
                receipts_script=receipts_script,
                env=env,
            )
            timing["vcs_wall_seconds"] += perf_counter() - t0

            measured_status = "passed" if passed else "failed"
            final_status = receipts.finish(receipt_path, out_dir, measured_status, hits_path)

            # Update advisor on the first measured round of each selected template
            if advisor_ctx is not None and state.get("pending_advisor_case") is not None:
                t0 = perf_counter()
                advisor_ctx.observe(
                    state["pending_advisor_case"],
                    final_status,
                    hits_path if final_status == "passed" else None,
                )
                timing["observe_seconds"] += perf_counter() - t0
                state["pending_advisor_case"] = None

            if hits_path is None:
                print(f"{dut_id} {method} round {rnd}: MISSING BITMAP ({result_str})", file=sys.stderr, flush=True)
                state["current_template"] = None
                state["round"] = rnd
                receipts.save(state_file, state)
                continue

            fb_out = subprocess.check_output(
                [sys.executable, str(FEEDBACK_TOOL), str(hits_path), str(covered_bin)],
                text=True,
            ).strip()
            new_cov, total_cov = map(int, fb_out.split())
            state["elf_cov"] += new_cov
            left_round = state["left_round"]
            if total_cov < 1_000_000:
                if new_cov < 100:
                    left_round -= 2
                elif new_cov < 500:
                    left_round -= 1
                elif new_cov >= 1000:
                    left_round += new_cov // 1000
            else:
                left_round += new_cov // 1000
                if state["prev_elf_cov"] < 100 and new_cov > 0:
                    left_round += 1
            budget_after = left_round

            if new_cov < args.l2_min_new_cov:
                state["low_gain_streak"] += 1
            else:
                state["low_gain_streak"] = 0

            # Optional L2: early replace if template stagnated and pool has strong positive predicted gain
            l2_triggered = False
            if (
                advisor_ctx is not None
                and args.l2_adaptive_replace
                and passed
                and left_round > 0
                and state["low_gain_streak"] >= args.l2_stagnation_rounds
            ):
                peek = advisor_ctx.peek_top()
                if peek.get("case_id") is not None and peek.get("score", 0.0) > args.l2_score_threshold:
                    l2_triggered = True
                    timing["l2_early_replaces"] += 1

            if passed and left_round > 0 and not l2_triggered:
                decision = "reuse"
                state["round_current"] += 1
                state["left_round"] = left_round - 1
            else:
                if l2_triggered:
                    decision = "replace_l2"
                elif passed:
                    decision = "replace"
                else:
                    decision = "replace_after_failure"
                state["prev_elf_cov"] = state["elf_cov"]
                state["elf_cov"] = 0
                state["round_current"] = 0
                state["left_round"] = 5
                state["low_gain_streak"] = 0
                state["current_template"] = None

            with feedback_log.open("a", encoding="utf-8") as fb_stream:
                fb_stream.write(
                    f"{kind}\t{rnd}\t{tpl['template_id']}\t{mutation_seed}\t{new_cov}\t{total_cov}\t"
                    f"{finding}\t{budget_before}\t{budget_after}\t{decision}\n"
                )
            if rnd % 10 == 0 or rnd == args.budget or rnd <= 5:
                print(
                    f"{dut_id} {method} [{rnd}/{args.budget}] tpl={tpl['template_id']} "
                    f"new={new_cov} total={total_cov} budget={budget_before}->{budget_after} next={decision}",
                    flush=True,
                )

            state["round"] = rnd
            receipts.save(state_file, state)

        if advisor_ctx is not None:
            timing["advisor_stats"] = advisor_ctx.stats()
        receipts.save(native_dir / "timing-breakdown.json", timing)
    finally:
        if gen_pool is not None:
            gen_pool.shutdown(wait=True, cancel_futures=True)
        if advisor_ctx is not None:
            advisor_ctx.close()
    return 0


def main():
    parser = argparse.ArgumentParser(description="Run MorFuzz vanilla or PreCov-enhanced convergence campaign")
    parser.add_argument("dut", choices=list(DUT_MAP))
    parser.add_argument("--experiment-root", type=Path, required=True)
    parser.add_argument("--campaign-seed", type=int, default=911)
    parser.add_argument("--mutation-seed-base", type=int, default=911)
    parser.add_argument("--template-offset", type=int, default=100000)
    parser.add_argument("--budget", type=int, required=True)
    parser.add_argument("--reuse-build-dir", type=Path, required=True)
    parser.add_argument("--mutate", type=int, default=1)
    parser.add_argument("--max-insns", type=int, default=2000)
    parser.add_argument("--simv-wall-seconds", type=int, default=180)
    parser.add_argument("--precov-advisor", action="store_true")
    parser.add_argument("--template-pool", type=int, default=8, help="L1 candidate template pool size M")
    parser.add_argument("--l2-adaptive-replace", action="store_true", help="Enable L2 stagnation-triggered replace")
    parser.add_argument("--l2-stagnation-rounds", type=int, default=2)
    parser.add_argument("--l2-min-new-cov", type=int, default=20)
    parser.add_argument("--l2-score-threshold", type=float, default=1e-4)
    parser.add_argument("--gen-workers", type=int, default=4)
    parser.add_argument("--graph-workers", type=int, default=4)
    parser.add_argument("--device", default="cuda")
    parser.add_argument("--corpus", type=Path)
    parser.add_argument("--checkpoint", type=Path)
    parser.add_argument("--use-root-target", action="store_true")
    parser.add_argument("--active-limit", type=int)
    parser.add_argument("--rotation-window", type=int, default=10)
    parser.add_argument("--reference-limit", type=int, default=8)
    parser.add_argument("--entropy-weight", type=float, default=0.1)
    args = parser.parse_args()
    raise SystemExit(run_campaign(args))


if __name__ == "__main__":
    main()
