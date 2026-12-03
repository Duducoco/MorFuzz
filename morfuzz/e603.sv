`timescale 1ns/1ps
`include "tb_defines.v"

module morfuzz_e603_adapter;
  import "DPI-C" function void morfuzz_init(
      input string elf, input string isa, input longint unsigned pc_offset,
      input int blind, input int synchronize_state,
      input longint unsigned payload_entry, input longint unsigned payload_end,
      input int strict_memory, input longint unsigned mem_base,
      input longint unsigned mem_size, input longint unsigned boot_addr);
  import "DPI-C" function void morfuzz_seed(input longint unsigned seed);
  import "DPI-C" function void morfuzz_set_control_flow_filter(input int enable);
  import "DPI-C" function void morfuzz_set_safe_mutation(input int enable);
  import "DPI-C" function longint unsigned morfuzz_mutate(
      input longint unsigned instruction, input longint unsigned pc);
  import "DPI-C" function int morfuzz_commit(
      input longint unsigned pc, input int unsigned instruction,
      input int check);
  import "DPI-C" function int morfuzz_write(
      input int unsigned destination, input longint unsigned value);
  import "DPI-C" function int morfuzz_expect_write(
      input int unsigned destination, input longint unsigned pc,
      input int unsigned instruction);
  import "DPI-C" function void morfuzz_raise_trap(input int unsigned cause);
  import "DPI-C" function int morfuzz_trap(
      input longint unsigned pc, input int unsigned cause,
      input int unsigned instruction);
  import "DPI-C" function longint unsigned morfuzz_mutations();
  import "DPI-C" function longint unsigned morfuzz_mutation_calls();

  string elf;
  string isa;
  int blind;
  int synchronize_state;
  int mutate_enable;
  int check_write;
  int max_payload_insns;
  int payload_insns;
  int status;
  int trace_enable;
  int ifu_trace_count;
  longint unsigned pc_offset;
  longint unsigned payload_start;
  longint unsigned payload_end;
  longint unsigned elf_start;
  longint unsigned elf_end;
  longint unsigned seed;
  logic [31:0] mutated;
  logic [31:0] force_value;
  logic [4:0] force_rs1;
  logic [4:0] force_rs2;
  logic force_rs1en;
  logic force_rs2en;
  bit rs_forced;
  logic [31:0] mutated_value[longint];
  logic [31:0] original_value[longint];
  bit has_mutation[longint];
  bit seen_pc[longint];
  logic [63:0] retired_pc;
  logic [63:0] retired_value;

  initial begin
    if (!$value$plusargs("morfuzz_elf=%s", elf)) $fatal(1, "missing +morfuzz_elf");
    if (!$value$plusargs("morfuzz_isa=%s", isa)) isa = "rv64imac_zicsr_zifencei";
    if (!$value$plusargs("morfuzz_pc_offset=%d", pc_offset)) pc_offset = 0;
    if (!$value$plusargs("morfuzz_blind=%d", blind)) blind = 1;
    if (!$value$plusargs("morfuzz_sync=%d", synchronize_state)) synchronize_state = 1;
    if (!$value$plusargs("morfuzz_payload_start=%h", payload_start))
      $fatal(1, "missing +morfuzz_payload_start");
    if (!$value$plusargs("morfuzz_payload_end=%h", payload_end))
      $fatal(1, "missing +morfuzz_payload_end");
    if (!$value$plusargs("morfuzz_elf_start=%h", elf_start)) elf_start = payload_start;
    if (!$value$plusargs("morfuzz_elf_end=%h", elf_end)) elf_end = payload_end;
    if (!$value$plusargs("morfuzz_mutate=%d", mutate_enable)) mutate_enable = 1;
    if (!$value$plusargs("morfuzz_check_write=%d", check_write)) check_write = 1;
    if (!$value$plusargs("morfuzz_max_payload_insns=%d", max_payload_insns))
      max_payload_insns = 2000;
    if (!$value$plusargs("morfuzz_seed=%d", seed)) seed = 1;
    trace_enable = $test$plusargs("morfuzz_trace");
    ifu_trace_count = 0;
    rs_forced = 1'b0;
    payload_insns = 0;
    morfuzz_init(elf, isa, pc_offset, blind, synchronize_state, payload_start,
                 payload_end, 0, 64'h6000_0000, 64'h0100_0000,
                 64'h6000_1000);
    morfuzz_seed(seed);
    morfuzz_set_control_flow_filter(1);
    morfuzz_set_safe_mutation(2);
  end

  always @(negedge `CPU_CORE_WRAPPER.core_clk_aon) begin
    if (rs_forced) begin
      release `EXU.ir_hi;
      release `EXU.ir_lw;
      release `EXU.rf_rs1idx;
      release `EXU.rf_rs2idx;
      release `EXU.dec_rs1en;
      release `EXU.dec_rs2en;
      rs_forced = 1'b0;
    end
    if (mutate_enable && `CPU_CORE_WRAPPER.core_reset_n &&
        `CPU_CORE.ifu_o_valid && `CPU_CORE.ifu_o_ready &&
        `CPU_CORE.ifu_o_pc_vld) begin
      automatic logic [63:0] fetch_pc = `CPU_CORE.ifu_o_pc;
      if (!seen_pc[fetch_pc]) begin
        seen_pc[fetch_pc] = 1'b1;
        original_value[fetch_pc] = `CPU_CORE.ifu_o_ir;
        mutated = morfuzz_mutate({32'b0, original_value[fetch_pc]}, fetch_pc);
        if (trace_enable && ifu_trace_count < 512) begin
          $display("MORFUZZ IFU pc=%016h ir=%08h mut=%08h",
                   fetch_pc, original_value[fetch_pc], mutated);
          ifu_trace_count = ifu_trace_count + 1;
        end
        if (mutated != original_value[fetch_pc]) begin
          mutated_value[fetch_pc] = mutated;
          has_mutation[fetch_pc] = 1'b1;
        end
      end
      if (has_mutation[fetch_pc])
        begin
          force_value = mutated_value[fetch_pc];
          force `EXU.ir_hi = force_value[31:16];
          force `EXU.ir_lw = force_value[15:0];
          force_rs1 = force_value[19:15];
          force_rs2 = force_value[24:20];
          force_rs1en = 1'b1;
          force_rs2en = 1'b1;
          force `EXU.rf_rs1idx = force_rs1;
          force `EXU.rf_rs2idx = force_rs2;
          force `EXU.dec_rs1en = force_rs1en;
          force `EXU.dec_rs2en = force_rs2en;
          rs_forced = 1'b1;
        end
      else
        begin
          release `EXU.ir_hi;
          release `EXU.ir_lw;
        end
    end
  end

  always @(posedge `CPU_CORE_WRAPPER.core_clk_aon) begin
    if (`CPU_CORE_WRAPPER.core_reset_n) begin
      if (`CPU_CORE_WRAPPER.trace_iexception) begin
        if (`CPU_CORE_WRAPPER.trace_interrupt) begin
          morfuzz_raise_trap(`CPU_CORE_WRAPPER.trace_cause[31:0]);
        end else begin
          automatic logic [31:0] trap_instr =
              `CPU_CORE_WRAPPER.trace_instr;
          automatic logic [63:0] trap_pc =
              `CPU_CORE_WRAPPER.trace_iaddr;
          status = morfuzz_trap(trap_pc, `CPU_CORE_WRAPPER.trace_cause,
                                trap_instr);
          if (status != 0) begin
            $display("MORFUZZ TRAP ERROR %0d at %016h", status, trap_pc);
            $finish;
          end
        end
      end

      if (`CPU_CORE_WRAPPER.trace_cmt_ena &&
          !`CPU_CORE_WRAPPER.trace_iexception) begin
        automatic logic [63:0] commit_pc =
            `CPU_CORE_WRAPPER.trace_iaddr;
        automatic logic [31:0] retired_instr =
            `CPU_CORE_WRAPPER.trace_instr;
        automatic logic [4:0] retired_rd;
        retired_pc = commit_pc;
        retired_rd = retired_instr[11:7];
        if (trace_enable)
          $display("MORFUZZ TRACE pc=%016h insn=%08h wb=%0d%0d%0d",
                   retired_pc, retired_instr,
                   `EXU.rf_wbck_ena1, `EXU.rf_wbck_ena2,
                   `EXU.rf_wbck_ena3);
        if (retired_pc >= payload_start && retired_pc < payload_end) begin
          automatic logic [4:0] rd = retired_rd;
          automatic logic first =
              `EXU.rf_wbck_ena1 && `EXU.rf_wbck_rdidx1 == rd;
          automatic logic second =
              `EXU.rf_wbck_ena2 && `EXU.rf_wbck_rdidx2 == rd;
          automatic logic third =
              `EXU.rf_wbck_ena3 && `EXU.rf_wbck_rdidx3 == rd;
          payload_insns = payload_insns + 1;
          status = morfuzz_commit(retired_pc, retired_instr, 1);
          if (status != 0) begin
            $display("MORFUZZ MISMATCH %0d at %016h", status, retired_pc);
            $finish;
          end
          if (check_write && (first || second || third)) begin
            status = morfuzz_expect_write(rd, retired_pc,
                                          retired_instr);
            if (status != 0) begin
              $display("MORFUZZ EXPECT ERROR %0d at %016h", status, retired_pc);
              $finish;
            end
            retired_value = first ? `EXU.rf_wbck_wdat1 :
                            second ? `EXU.rf_wbck_wdat2 : `EXU.rf_wbck_wdat3;
            status = morfuzz_write(rd, retired_value);
            if (status != 0) begin
              $display("MORFUZZ WRITEBACK ERROR %0d at %016h", status, retired_pc);
              $finish;
            end
          end
          if (payload_insns >= max_payload_insns) begin
            $display("MORFUZZ DONE instructions=%0d mutations=%0d calls=%0d",
                     payload_insns, morfuzz_mutations(), morfuzz_mutation_calls());
            $finish;
          end
        end else if (retired_pc >= elf_start && retired_pc < elf_end) begin
          status = morfuzz_commit(retired_pc, retired_instr, 0);
          if (status != 0) begin
            $display("MORFUZZ SYNC ERROR %0d at %016h", status, retired_pc);
            $finish;
          end
        end
      end
    end
  end

  final $display("MORFUZZ FINAL mutations=%0d calls=%0d", morfuzz_mutations(),
                 morfuzz_mutation_calls());
endmodule

bind tb_top morfuzz_e603_adapter morfuzz_adapter();
