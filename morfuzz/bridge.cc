#define _GLIBCXX_USE_CXX11_ABI 0

#include <cstdint>
#include <cstdlib>
#include <cstdio>
#include <exception>
#include <string>
#include <unordered_map>
#include <vector>

#define private public
#include "cj.h"
#undef private
#include "trap.h"

namespace {

config_t* configuration = nullptr;
cosim_cj_t* simulator = nullptr;
std::uint64_t pc_offset = 0;
bool rv32_target = false;
bool blind_mode = false;
bool synchronize_mode = false;
bool control_flow_filter = false;
int safe_mutation_mode = 0;
std::uint64_t payload_start_pc = 0;
std::uint64_t payload_end_pc = ~0ULL;
std::uint64_t mutation_count = 0;
std::uint64_t mutation_calls = 0;
bool debug_mutate = false;
std::vector<mem_cfg_t> extra_memory;
std::unordered_map<std::uint64_t, std::uint32_t> mutated_instructions;

inline std::uint64_t reference_pc(std::uint64_t pc) {
  return pc + pc_offset;
}

inline std::uint64_t target_pc(std::uint64_t pc) {
  if (!rv32_target) return pc;
  return static_cast<std::uint64_t>(
      static_cast<std::int64_t>(static_cast<std::int32_t>(pc)));
}

inline bool is_control_flow(std::uint64_t instruction) {
  switch (instruction & 0x7f) {
    case 0x63:
    case 0x67:
    case 0x6f:
      return true;
    default:
      return false;
  }
}

inline std::uint32_t constrain_mutation(std::uint32_t original,
                                        std::uint32_t mutated,
                                        bool preserve_rd) {
  const std::uint32_t opcode = original & 0x7fU;
  if (opcode != 0x33U && opcode != 0x3bU) return original;
  mutated = (mutated & ~0x7fU) | opcode;
  mutated = (mutated & ~0x7000U) | (original & 0x7000U);
  mutated = (mutated & ~0xfe000000U) | (original & 0xfe000000U);
  if (preserve_rd)
    mutated = (mutated & ~0xf80U) | (original & 0xf80U);
  return mutated;
}

}  // namespace

extern "C" void morfuzz_add_memory(std::uint64_t base,
                                   std::uint64_t size) {
  if (size != 0) extra_memory.emplace_back(base, size);
}

extern "C" void morfuzz_init(const char* elf, const char* isa,
                             std::uint64_t offset, int blind,
                             int synchronize_state,
                             std::uint64_t payload_entry,
                             std::uint64_t payload_end, int strict_memory,
                             std::uint64_t mem_base, std::uint64_t mem_size,
                             std::uint64_t boot_addr) {
  delete simulator;
  simulator = nullptr;
  delete configuration;

  configuration = new config_t();
  configuration->isa = isa;
  configuration->elffiles = std::vector<std::string>{elf};
  configuration->blind = blind != 0;
  configuration->commit_ecall = true;
  configuration->sync_state = synchronize_state != 0;
  configuration->verbose = false;
  configuration->boot_addr = boot_addr;
  if (mem_size != 0 || !extra_memory.empty()) {
    std::vector<mem_cfg_t> layout{
        mem_cfg_t(0x80000000ULL, 0x10000000ULL)};
    if (mem_size != 0) layout.emplace_back(mem_base, mem_size);
    for (const auto& region : extra_memory) layout.push_back(region);
    configuration->mem_layout = layout;
  }
  extra_memory.clear();
  pc_offset = offset;
  rv32_target = std::string(isa).compare(0, 4, "rv32") == 0;
  blind_mode = blind != 0;
  synchronize_mode = synchronize_state != 0;
  payload_start_pc = payload_entry;
  payload_end_pc = payload_end;
  mutation_count = 0;
  mutation_calls = 0;
  debug_mutate = std::getenv("MORFUZZ_DEBUG_MUTATE") != nullptr;
  mutated_instructions.clear();
  control_flow_filter = false;
  safe_mutation_mode = 0;
  simulator = new cosim_cj_t(*configuration);
  simulator->start_randomize = false;
  if (payload_entry != 0 && payload_end > payload_entry) {
    simulator->fuzz_handler_start_addr = payload_entry;
    simulator->fuzz_handler_end_addr = payload_end;
    simulator->fuzz_loop_entry_addr = payload_entry;
    simulator->fuzz_loop_exit_addr = payload_end;
  }
  if (strict_memory) {
    for (std::uint64_t address :
         {0x0ULL, 0x3000ULL, 0x2000000ULL, 0x64000000ULL, 0xc000000ULL})
      simulator->bus.devices.erase(address);
  }

  auto* state = simulator->get_harts().at(0)->get_state();
  if (rv32_target && !simulator->va_enable) {
    constexpr std::uint64_t high = 0xffffffff00000000ULL;
    simulator->fuzz_handler_start_addr |= high;
    simulator->fuzz_handler_end_addr |= high;
    simulator->fuzz_loop_entry_addr |= high;
    simulator->fuzz_loop_exit_addr |= high;
  }
  std::fprintf(stderr, "[MORFUZZ] reference initialized at %016llx\n",
               static_cast<unsigned long long>(state->pc));
}

extern "C" unsigned long long morfuzz_mutate(unsigned long long instruction,
                                             unsigned long long pc) {
  if (!simulator || instruction == 0) return instruction;
  try {
    ++mutation_calls;
    const std::uint64_t mutated_pc = target_pc(reference_pc(pc));
    std::uint64_t mutated = instruction;
    const std::uint64_t low_pc = pc & 0xffffffffULL;
    const bool in_payload =
        low_pc >= (payload_start_pc & 0xffffffffULL) &&
        low_pc < (payload_end_pc & 0xffffffffULL);
    if (debug_mutate && mutation_calls <= 400)
      std::fprintf(stderr,
                   "[MUT] call=%llu pc=%016llx insn=%08llx low_pc=%08llx "
                   "range=%08llx..%08llx in_payload=%d hint=%d\n",
                   static_cast<unsigned long long>(mutation_calls),
                   static_cast<unsigned long long>(pc),
                   static_cast<unsigned long long>(instruction),
                   static_cast<unsigned long long>(low_pc),
                   static_cast<unsigned long long>(payload_start_pc & 0xffffffffULL),
                   static_cast<unsigned long long>(payload_end_pc & 0xffffffffULL),
                   in_payload ? 1 : 0, static_cast<int>(hint_insn(instruction)));
    if (in_payload && hint_insn(instruction) == not_hint) {
      masker_inst_t insn(instruction, rv32_target ? rv32 : rv64, mutated_pc);
      decode_inst_opcode(&insn);
      mutated = insn.mutation(false);
      if (safe_mutation_mode != 0)
        mutated = constrain_mutation(static_cast<std::uint32_t>(instruction),
                                     static_cast<std::uint32_t>(mutated),
                                     safe_mutation_mode == 2);
      if (control_flow_filter &&
          is_control_flow(instruction) && !is_control_flow(mutated))
        mutated = instruction;
      insn.record_to_history(mutated);
    }
    if (debug_mutate && mutation_calls <= 400)
      std::fprintf(stderr, "[MUT] result=%08llx changed=%d\n",
                   static_cast<unsigned long long>(mutated),
                   mutated != instruction ? 1 : 0);
    if (mutated != instruction) {
      const std::uint64_t store_pc = reference_pc(pc);
      mutated_instructions[store_pc] = static_cast<std::uint32_t>(mutated);
      if (debug_mutate)
        std::fprintf(stderr, "[MUTMAP] pc=%016llx insn=%08x\n",
                     static_cast<unsigned long long>(store_pc),
                     static_cast<std::uint32_t>(mutated));
      if ((instruction & 3) == 3)
        simulator->get_harts().at(0)->get_mmu()->store<std::uint32_t>(
            store_pc, static_cast<std::uint32_t>(mutated));
      else
        simulator->get_harts().at(0)->get_mmu()->store<std::uint16_t>(
            store_pc, static_cast<std::uint16_t>(mutated));
      if (debug_mutate) {
        auto* store_mmu = simulator->get_harts().at(0)->get_mmu();
        auto readback = store_mmu->load_insn(store_pc);
        std::fprintf(stderr, "[MUTSTORE] pc=%016llx want=%08x got=%08x\n",
                     static_cast<unsigned long long>(store_pc),
                     static_cast<std::uint32_t>(mutated),
                     static_cast<std::uint32_t>(readback.insn.bits()));
      }
      simulator->get_harts().at(0)->get_mmu()->flush_icache();
      ++mutation_count;
    }
    return mutated;
  } catch (const std::exception& error) {
    if (debug_mutate)
      std::fprintf(stderr, "[MUT] exception at pc=%016llx: %s\n",
                   static_cast<unsigned long long>(pc), error.what());
    return instruction;
  } catch (...) {
    if (debug_mutate)
      std::fprintf(stderr, "[MUT] unknown exception at pc=%016llx\n",
                   static_cast<unsigned long long>(pc));
    return instruction;
  }
}

extern "C" int morfuzz_commit(unsigned long long pc, unsigned int instruction,
                              int check) {
  if (!simulator) return 1;
  try {
  auto* state = simulator->get_harts().at(0)->get_state();
  const std::uint64_t mask = rv32_target ? 0xffffffffULL : ~0ULL;
  const std::uint64_t wanted = reference_pc(pc) & mask;
  int skipped = 0;
  bool already_executed = false;
  while ((state->pc & mask) != wanted) {
    if ((state->last_pc & mask) == wanted) {
      already_executed = true;
      break;
    }
    if (++skipped > 100000) {
      std::fprintf(stderr,
                   "[MORFUZZ] cannot resynchronize: sim=%016llx dut=%016llx\n",
                   static_cast<unsigned long long>(state->pc & mask),
                   static_cast<unsigned long long>(wanted));
      return 254;
    }
    auto* processor = simulator->get_harts().at(0);
    auto fetched = processor->get_mmu()->load_insn(state->pc);
    std::uint32_t skipped_instruction =
        static_cast<std::uint32_t>(fetched.insn.bits());
    const auto mutated = mutated_instructions.find(state->pc & mask);
    if (mutated != mutated_instructions.end())
      skipped_instruction = mutated->second;
    if (debug_mutate && skipped < 32)
      std::fprintf(stderr,
                   "[SYNC] state=%016llx wanted=%016llx insn=%08x mapped=%d\n",
                   static_cast<unsigned long long>(state->pc & mask),
                   static_cast<unsigned long long>(wanted), skipped_instruction,
                   mutated != mutated_instructions.end() ? 1 : 0);
    simulator->cosim_commit_stage(
        0, state->pc, skipped_instruction, false);
    simulator->start_randomize = false;
  }
  if (!already_executed)
    simulator->cosim_commit_stage(0, reference_pc(pc), instruction, false);
  simulator->start_randomize = false;

  if (!check) return 0;

  const std::uint64_t simulated_pc = state->last_pc & mask;
  const std::uint64_t observed_pc = wanted;
  const std::uint32_t simulated_instruction =
      static_cast<std::uint32_t>(state->last_insn);
  if (simulated_pc != observed_pc ||
      simulated_instruction != instruction) {
    std::printf("[MORFUZZ] PC SIM %016llx, DUT %016llx\n",
                static_cast<unsigned long long>(simulated_pc),
                static_cast<unsigned long long>(observed_pc));
    std::printf("[MORFUZZ] INSN SIM %08x, DUT %08x\n", simulated_instruction,
                instruction);
    if (blind_mode) {
      simulator->set_tohost(1);
      return 0;
    }
    return 255;
  }
  return 0;
  } catch (...) {
    std::fprintf(stderr, "[MORFUZZ] reference exception at %016llx\n",
                 static_cast<unsigned long long>(pc));
    return 253;
  }
}

extern "C" int morfuzz_trap(unsigned long long pc, unsigned int cause,
                            unsigned int instruction) {
  if (!simulator) return 1;
  try {
    auto* state = simulator->get_harts().at(0)->get_state();
    const std::uint64_t mask = rv32_target ? 0xffffffffULL : ~0ULL;
    const std::uint64_t wanted = reference_pc(pc) & mask;
    int skipped = 0;
    while ((state->pc & mask) != wanted) {
      if (++skipped > 100000) {
        std::fprintf(stderr,
                     "[MORFUZZ] trap resync failed: sim=%016llx dut=%016llx\n",
                     static_cast<unsigned long long>(state->pc & mask),
                     static_cast<unsigned long long>(wanted));
        return 254;
      }
      auto* processor = simulator->get_harts().at(0);
      auto fetched = processor->get_mmu()->load_insn(state->pc);
      std::uint32_t skipped_instruction =
          static_cast<std::uint32_t>(fetched.insn.bits());
      const auto mutated = mutated_instructions.find(state->pc & mask);
      if (mutated != mutated_instructions.end())
        skipped_instruction = mutated->second;
      simulator->cosim_commit_stage(0, state->pc, skipped_instruction, false);
      simulator->start_randomize = false;
    }
    auto* processor = simulator->get_harts().at(0);
    if ((cause & 0x20U) != 0) {
      simulator->cosim_raise_trap(0, cause);
    } else {
      insn_trap_t trap(cause & 0x1fU, false, instruction);
      processor->take_trap(trap, wanted);
    }
    simulator->start_randomize = false;
    return 0;
  } catch (...) {
    std::fprintf(stderr, "[MORFUZZ] trap exception at %016llx\n",
                 static_cast<unsigned long long>(pc));
    return 253;
  }
}

extern "C" int morfuzz_write(unsigned int destination,
                             unsigned long long value) {
  if (!simulator) return 1;
  try {
    if (rv32_target)
      value = static_cast<std::uint64_t>(
          static_cast<std::int64_t>(static_cast<std::int32_t>(value)));
    return simulator->cosim_judge_stage(0, destination, value, false);
  } catch (...) {
    return 1;
  }
}

extern "C" int morfuzz_expect_write(unsigned int destination,
                                    unsigned long long pc,
                                    unsigned int instruction) {
  if (!simulator || destination == 0) return 0;
  try {
    auto* state = simulator->get_harts().at(0)->get_state();
    return simulator->check_board.set(destination, state->XPR[destination],
                                      instruction, pc,
                                      simulator->get_mmio_access())
               ? 0
               : 1;
  } catch (...) {
    return 1;
  }
}

extern "C" int morfuzz_expect_float_write(unsigned int destination,
                                          unsigned long long pc,
                                          unsigned int instruction) {
  if (!simulator || destination == 0) return 0;
  try {
    auto* state = simulator->get_harts().at(0)->get_state();
    return simulator->f_check_board.set(destination, state->FPR[destination],
                                        instruction, pc,
                                        simulator->get_mmio_access())
               ? 0
               : 1;
  } catch (...) {
    return 1;
  }
}

extern "C" int morfuzz_float_write(unsigned int destination,
                                   unsigned long long value) {
  if (!simulator) return 1;
  try {
    return simulator->cosim_judge_stage(0, destination, value, true);
  } catch (...) {
    return 1;
  }
}

extern "C" void morfuzz_raise_trap(unsigned int cause) {
  if (simulator) simulator->cosim_raise_trap(0, cause);
}

extern "C" unsigned long long morfuzz_tohost() {
  return simulator ? simulator->get_tohost() : 0;
}

extern "C" unsigned long long morfuzz_mutations() { return mutation_count; }
extern "C" unsigned long long morfuzz_mutation_calls() { return mutation_calls; }

extern "C" void morfuzz_seed(unsigned long long seed) {
  masker_inst_t::random.seed(static_cast<std::uint32_t>(seed));
  masker_inst_t::reset_mutation_history();
}

extern "C" void morfuzz_set_control_flow_filter(int enable) {
  control_flow_filter = enable != 0;
}

extern "C" void morfuzz_set_safe_mutation(int enable) {
  safe_mutation_mode = enable;
}

extern "C" void morfuzz_clear_tohost() {
  if (simulator) simulator->set_tohost(0);
}
