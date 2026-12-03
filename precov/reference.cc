#include <cstdint>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#include "cj.h"

int main(int argc, char** argv) {
    if (argc != 7) {
        std::cerr << "usage: reference ELF ISA BEGIN END LOG PC_OFFSET\n";
        return 2;
    }
    const auto begin = std::stoull(argv[3], nullptr, 16);
    const auto end = std::stoull(argv[4], nullptr, 16);
    const auto pc_offset = std::stoull(argv[6], nullptr, 16);
    if (end <= begin || (end - begin) % 4 != 0) return 2;

    const bool rv32 = std::string(argv[2]).compare(0, 4, "rv32") == 0;
    config_t config;
    config.isa = argv[2];
    config.elffiles = std::vector<std::string>{argv[1]};
    config.sync_state = false;
    config.commit_ecall = true;
    if (rv32) {
        config.mem_layout = std::vector<mem_cfg_t>{mem_cfg_t(0x7ffff000, 0x1000000)};
    } else if (begin + pc_offset < 0x80000000) {
        config.mem_layout = std::vector<mem_cfg_t>{mem_cfg_t(0x60000000, 0x1000000),
                                                   mem_cfg_t(0x80000000, 0x1000000)};
    }
    cosim_cj_t reference(config);
    const auto reference_pc = [rv32, pc_offset](std::uint64_t pc) {
        return rv32 ? (pc ^ 0x80000000ULL) - 0x80000000ULL : pc + pc_offset;
    };
    auto* state = reference.get_harts().at(0)->get_state();
    state->pc = reference_pc(begin);
    std::ifstream log(argv[5]);
    if (!log) return 2;

    std::size_t compared = 0;
    std::string line;
    while (std::getline(log, line)) {
        if (line.compare(0, 14, "PRECOV_RETIRE ") != 0) continue;
        std::istringstream event(line.substr(14));
        std::uint64_t pc, value;
        std::uint32_t instruction, destination;
        if (!(event >> std::hex >> pc)) {
            std::cerr << "Invalid retirement PC: " << line << '\n';
            return 1;
        }
        if (pc < begin || pc >= end) continue;
        if (!(event >> instruction >> destination) || state->pc != reference_pc(pc) ||
            state->pc == reference_pc(end) || destination > 31) {
            std::cerr << "Unexpected retirement event: " << line << '\n';
            return 1;
        }
        const auto opcode = instruction & 0x7f;
        std::uint32_t expected_destination = 0;
        if (opcode == 0x13 || opcode == 0x33 || opcode == 0x6f) {
            expected_destination = (instruction >> 7) & 31;
        } else if (opcode != 0x63) {
            std::cerr << "Unsupported fixed-test instruction: " << line << '\n';
            return 1;
        }
        if (destination != expected_destination ||
            reference.cosim_commit_stage(0, reference_pc(pc), instruction, true) != 0 ||
            (destination != 0 && (!(event >> value) ||
             reference.cosim_judge_stage(0, destination, value, false) != 0))) {
            std::cerr << "MorFuzz retirement or writeback mismatch: " << line << '\n';
            return 1;
        }
        ++compared;
    }
    if (!compared || state->pc != reference_pc(end)) {
        std::cerr << "Incomplete retirement trace\n";
        return 1;
    }
    std::cout << "MorFuzz compared " << compared << " retirements\n";
}
