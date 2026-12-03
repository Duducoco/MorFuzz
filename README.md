# MorFuzz: Fuzzing Processor via Runtime Instruction Morphing enhanced Synchronizable Co-simulation

MorFuzz is a generic RISC-V processor fuzzing framework that can efficiently detect software triggerable functional bugs.
Different from existing works, MorFuzz uses a novel dynamic mutation technique, named Instruction Morphing, to generate diverse and meaningful instruction streams on the fly.
MorFuzz was evaluated on three famous RISC-V processors (i.e., BOOM, CVA6, and Rocket) and found 17 previously unknown bugs.
For more details, please see our [Usenix Security 2023 paper](https://www.usenix.org/conference/usenixsecurity23/presentation/xu-jinyan).

This repository only contains libraries and scripts for artifact evaluation.
You can get the source code of the [starship soc](https://github.com/sycuricon/starship), the [co-simulation framework](https://github.com/sycuricon/riscv-isa-cosim), and the [stimulus template generator](https://github.com/sycuricon/razzle-legacy) from their respective repositories.

## Set-up

> MorFuzz uses Synopsys VCS for RTL simulation, therefore you need to obtain a license to run the scripts in this repository.
>
> Now, the latest MorFuzz can work with Verilator, get more details from the [starship soc](https://github.com/sycuricon/starship).

MorFuzz is evaluated on CentOS 7.9.2009 with the following dependencies:

```bash
sudo yum -y groupinstall "Development Tools"
sudo yum -y install redhat-lsb libXScrnSaver centos-release-scl dtc
sudo yum -y install devtoolset-10
```

Besides, you also need to install dependencies from [riscv-dv](https://github.com/chipsalliance/riscv-dv) and [riscv-torture](https://github.com/ucb-bar/riscv-torture).

Second, clone the repository and execute the setup script.

```bash
git clone https://github.com/sycuricon/MorFuzz.git
cd MorFuzz
git submodule update --init --recursive
export ARTIFACT_ROOT=$(pwd)
./scripts/setup.sh
```

Next, download the MorFuzz pre-built binaries `morfuzz_bin.zip` from [link](https://zenodo.org/record/8055696) and unzip it.
You also need to place the decompressed `morfuzz_bin` directory under the root directory of the MorFuzz repository.

And if you want to run DifuzzRTL related experiments, you also need to download input sets `difuzzrtl_[0-4].zip` from [link](https://zenodo.org/record/8055696).

The final directory hierarchy of the project is as follows:

```
MorFuzz
├── dep
├── morfuzz_bin
│   ├── cj
│   └── razzle
├── patch
├── scripts
└── src
```



## Execution

Before running MorFuzz, you need to set up the environment variables:

```bash
export ARTIFACT_ROOT=#absolute path to MorFuzz#
export DIFUZZRTL_INPUT=<absolute path to one decompressed difuzzrtl input set>
source $ARTIFACT_ROOT/scripts/env.sh
```

There are four experiments under `src` directory, and each experiment has its own `README.md` file to describe how to run it.
Generally, you can run the experiment by executing the corresponding script under `scripts` directory at the root of this repository.
To test the basic functionality of MorFuzz, you can run the following command:

```bash
./scripts/basic.sh
```

And if the test passes, you can find the `*** PASSED ***` message.

## PreCov-Lab fixed-test regression

From the PreCov-Lab root, run the four workspace DUTs using their existing VCS builds and fixed assembly fixtures.

```bash
bash baselines/MorFuzz/scripts/precov-smoke.sh all
```

Select a single DUT with `rocket`, `e603`, `c910`, or `VexRiscv`. The entry point reads the workspace builds and fixtures from `dv/out/builds` and `dv/out/coverage/training-corpus/tests`. Set `PRECOV_BUILDS` or `PRECOV_CORPUS` to use another build or corpus directory. Rocket uses `test-env` from its source build by default. C910 uses its bundled toolchain if `TOOL_EXTENSION` does not point to a directory.

Each test runs against a private copy of the simulation build. The default output is a fresh directory under `baselines/MorFuzz/build`, with `program.S`, `program.elf`, `run.log`, `hits.bin`, and the matching VCS point table for each DUT. A second argument selects a new output directory. A passing result requires both the DUT's existing pass check and a bitmap that matches its point table.

Run the original MorFuzz Rocket co-simulation with the bundled fixed ELF on Rocky Linux 9.8 using `bash baselines/MorFuzz/scripts/precov-reference-smoke.sh`. This script uses the Zenodo artifact extracted under `morfuzz_bin`, or the extracted directory specified by `MORFUZZ_PRERELEASE`. It compiles the C++ bridge with the legacy libstdc++ ABI used by the prebuilt reference libraries and omits FSDB. The script writes the build and simulation log to a fresh directory under `build/precov-reference.*`.

## PreCov-Lab fixed-program co-simulation

After extracting the Zenodo libraries, run this command from the PreCov-Lab root.

```bash
bash baselines/MorFuzz/scripts/precov-cosim.sh all
```

The entry point also accepts `rocket`, `e603`, `c910`, or `VexRiscv`. It uses the existing workspace VCS build and run scripts and adds the read-only retirement monitors from `precov/`. Set `MORFUZZ_PRERELEASE` if the libraries are stored outside `morfuzz_bin`. Rocket and GenFull use the generated RTL from `dv/out/builds` by default. Rocket also uses that build's `test-env` and the FESVR installation specified by `SPIKE_ROOT` or located next to the `spike` executable.

Each fixture runs the shared directed integer program between `precov_begin` and `precov_end`. The program exercises dependent arithmetic, a loop, taken and untaken branches, and a jump. The MorFuzz reference starts at `precov_begin` and compares every retirement through the marked region, including instructions without a register write. It checks the PC, instruction encoding, destination register and writeback value, and requires that the reference reach `precov_end`. The existing runner checks the DUT's platform-specific exit. The C910 fixture disables ROB instruction folding and uses a relocated copy of its ELF for the reference model. The VCS run and its log retain the original C910 addresses. The platform-specific boot and exit code executes in VCS outside the comparison region.

Each invocation creates `build/precov-cosim.*` with `run/run.log`, `reference.log`, `run/hits.bin` and `build/points.xz` under each DUT directory. Use the point table from the instrumented build when reading its bitmap.

## MorFuzz runtime instruction mutation for the four DUTs

`scripts/precov-morfuzz.sh` adds MorFuzz runtime instruction mutation to the four workspace DUTs without changing their VCS run scripts:

From the PreCov-Lab root, install the Razzle Python dependencies with:

```bash
python3 -m pip install --target baselines/MorFuzz/morfuzz/razzle-legacy/vendor \
    bitstring==4.4.0 python-constraint==1.4.0
```

Set `VCS_HOME` to your local Synopsys VCS installation before running the script.

```bash
bash baselines/MorFuzz/scripts/precov-morfuzz.sh all 1
```

The first argument selects `all`, `genfull` (the `VexRiscv` DUT), `rocket`, `e603`, or `c910`; the second argument is the number of mutation rounds. Add `MORFUZZ_BUILD_ROOT` to move the instrumented builds, and `MORFUZZ_ROUND_TIMEOUT` to change the per-round wall limit.

The script builds instrumented `simv` binaries under `build/precov-morfuzz`, then writes one directory per DUT and round under `build/precov-morfuzz/results`. Each round contains the generated or fixed `program.S`, the ELF/image, VCS coverage bitmap, and `run.log`. `coverage-feedback.tsv` records template IDs, newly covered VCS points, cumulative coverage, the remaining-round budget, findings, and each scheduling decision. Coverage is accumulated independently for each DUT and reset for each invocation. The command's round count is a campaign-wide upper bound.

Runtime mutation seeds start from a fresh random 32-bit base on each invocation and increase by round number. Set `MORFUZZ_SEED_BASE` to reproduce a particular sequence; the exact per-round seed is written to `coverage-feedback.tsv`.

For Rocket or C910 regression across distinct Razzle programs, set `MORFUZZ_FRESH_TEMPLATE_EACH_ROUND=1`. This diagnostic option generates a new Razzle template every round instead of applying the coverage-budget reuse decision.

All four DUTs generate and cache Razzle templates for reuse. Rocket uses an RV64IM M-mode integer profile. Each Rocket round records the Razzle seed in `template-seed` and the generated source and ELF under `program/`. VCS preloads the same ELF used by the Spike reference. Razzle's pass sequence reports completion through FESVR. The script captures each DUT's VCS bitmap using its existing point-table adapter, then unions the bitmap and counts new points with `scripts/coverage-feedback.py`.

Template scheduling follows the original MorFuzz `coverage_collector` policy: each DUT starts with a five-round budget; below one million cumulative points, fewer than 100 new points subtracts two rounds, fewer than 500 subtracts one, and at least 1000 adds `delta/1000` rounds. At or above one million points, it adds `delta/1000`, with one extra round when the previous template added fewer than 100 points and this round adds coverage. A successful round reuses the template while budget remains, consuming one round. Budget exhaustion or a non-passing run generates a new template and resets the budget. After more than ten successful reuses, Razzle keeps the base seed and varies the shuffle count, matching MorFuzz's excellent-template reshuffling branch. Here `delta` is the count of newly hit VCS bitmap points; original MorFuzz obtains its delta from the DUT's cumulative `io_covSum` signal.

The mutation injection points are:

- GenFull (`VexRiscv`): the instruction-bus response is replaced with a mutated RV32 instruction, and the same instruction is written into the Spike reference memory.
- Rocket: the adapter mutates the instruction in IBuf. The runner redirects stdin from `/dev/null`. Rocket's FESVR and MorFuzz's Spike reference use separate hidden-symbol FESVR copies so they can coexist in one `simv`.
- e603: the adapter uses the current IFU PC and instruction at the valid/ready handshake, forces the instruction and operand indices inside EXU, and compares the DUT's retirement trace against Spike.
- C910: the ELF is linked at `0x4000`, a `jal x0, 0x4000` trampoline is placed at address 0, and `.data` starts at `0x40000`. The adapter mutates all three IFU-to-IDU instruction slots (`ifu_idu_ib_inst0/1/2_data`) and uses the same addresses in the Spike reference. ROB instruction folding is disabled.

The reference model executes the mutated bytes directly: the bridge patches the reference instruction memory, records a `PC -> mutated instruction` map for resynchronization, and flushes the Spike I-cache, instead of relying on MorFuzz's replay history. This also handles RV32 sign-extended program counters.

All four DUT adapters restrict mutations to register-register integer ALU instructions (`OP`/`OP-32`) and preserve the opcode, `funct3`, and `funct7`. Rocket and e603 also preserve `rd`, keeping the fixture's loop counter writes and e603's destination dependencies intact. The bridge supports unrestricted mutation when `morfuzz_set_safe_mutation(0)` is used.

C910 writeback checking snapshots `IID -> preg/rd/seq` at retirement, keeps a short per-preg writeback history, and waits for the first writeback after the allocation sequence. This fixes the original mispairing where a later instruction reused the same physical register before the retiring instruction was checked.

Useful debug switches:

- `MORFUZZ_MUTATE=0` disables mutation for Rocket, e603, and C910.
- `MORFUZZ_MAX_INSNS=N` changes the Rocket, e603, and C910 payload retirement limit.
- `MORFUZZ_TRACE=1` adds Rocket, e603, and C910 traces to `run.log`.
- e603 defaults to strict PC and instruction comparison. Its writeback check is diagnostic and opt-in via `MORFUZZ_CHECK_WRITE=1` because a long-pipeline writeback can share the destination register of a different instruction in the retirement trace.
- `MORFUZZ_DEBUG_MUTATE=1` adds bridge mutation/resynchronization diagnostics.

A round can end at the payload limit (`MORFUZZ DONE`), on a platform PASS, or on a timeout, failure, or differential error. The four-DUT entry point uses the original dynamic round-budget policy with each round's VCS bitmap as coverage feedback. `coverage-feedback.tsv` records budget changes and reuse/replacement decisions.


### Attribution

```
@inproceedings{xu2023morfuzz,
  title={$\{$MorFuzz$\}$: Fuzzing Processor via Runtime Instruction Morphing enhanced Synchronizable Co-simulation},
  author={Xu, Jinyan and Liu, Yiyuan and He, Sirui and Lin, Haoran and Zhou, Yajin and Wang, Cong},
  booktitle={32nd USENIX Security Symposium (USENIX Security 23)},
  pages={1307--1324},
  year={2023}
}

```
