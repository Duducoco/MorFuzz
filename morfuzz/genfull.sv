`timescale 1ns/1ps

module morfuzz_genfull_adapter;
  import "DPI-C" function void morfuzz_init(
      input string elf, input string isa, input longint unsigned pc_offset,
      input int blind, input int synchronize_state,
      input longint unsigned payload_entry, input longint unsigned payload_end,
      input int strict_memory, input longint unsigned mem_base,
      input longint unsigned mem_size, input longint unsigned boot_addr);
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
  import "DPI-C" function void morfuzz_set_safe_mutation(input int enable);
  import "DPI-C" function longint unsigned morfuzz_tohost();
  import "DPI-C" function longint unsigned morfuzz_mutations();
  import "DPI-C" function longint unsigned morfuzz_mutation_calls();

  localparam logic [31:0] MemoryBase = 32'h80000000;
  localparam logic [31:0] MemoryBytes = 32'h00200000;

  string elf;
  string isa;
  int blind;
  int synchronize_state;
  int strict_memory;
  int mutate_enable;
  int trace_enable;
  int max_rounds;
  int rounds;
  int max_payload_insns;
  int payload_insns;
  int status;
  longint unsigned pc_offset;
  longint unsigned payload_start;
  longint unsigned payload_end;
  longint unsigned elf_start;
  longint unsigned elf_end;
  logic [31:0] mutated;
  logic [31:0] mutated_value[0:MemoryBytes/4-1];
  bit mutated_word[0:MemoryBytes/4-1];
  logic [31:0] retired_pc;
  logic [63:0] retired_value;

  initial begin
    if (!$value$plusargs("morfuzz_elf=%s", elf)) begin
      $display("MORFUZZ missing +morfuzz_elf");
      $fatal(1);
    end
    if (!$value$plusargs("morfuzz_isa=%s", isa))
      isa = "rv32im_zicsr_zifencei";
    if (!$value$plusargs("morfuzz_pc_offset=%d", pc_offset))
      pc_offset = 0;
    if (!$value$plusargs("morfuzz_blind=%d", blind))
      blind = 1;
    if (!$value$plusargs("morfuzz_sync=%d", synchronize_state))
      synchronize_state = 1;
    if (!$value$plusargs("morfuzz_strict_memory=%d", strict_memory))
      strict_memory = 0;
    if (!$value$plusargs("morfuzz_rounds=%d", max_rounds))
      max_rounds = 1;
    if (!$value$plusargs("morfuzz_payload_start=%h", payload_start))
      $fatal(1, "MORFUZZ missing +morfuzz_payload_start");
    if (!$value$plusargs("morfuzz_payload_end=%h", payload_end))
      $fatal(1, "MORFUZZ missing +morfuzz_payload_end");
    if (!$value$plusargs("morfuzz_elf_start=%h", elf_start))
      elf_start = 32'h80000000;
    if (!$value$plusargs("morfuzz_elf_end=%h", elf_end))
      elf_end = 32'h80010000;
    if (!$value$plusargs("morfuzz_mutate=%d", mutate_enable))
      mutate_enable = 1;
    if (!$value$plusargs("morfuzz_max_payload_insns=%d", max_payload_insns))
      max_payload_insns = 2000;
    trace_enable = $test$plusargs("morfuzz_trace");
    rounds = 0;
    payload_insns = 0;
    morfuzz_init(elf, isa, pc_offset, blind, synchronize_state, payload_start,
                 payload_end, strict_memory, 0, 0, 32'h80000000);
    morfuzz_set_safe_mutation(1);
  end

  always @(negedge genfull_corpus_tb.clock) begin
    if (mutate_enable && !genfull_corpus_tb.reset &&
        genfull_corpus_tb.dut.iBus_rsp_valid) begin
      automatic logic [31:0] fetch_pc = genfull_corpus_tb.fetch_address;
      automatic int index = (fetch_pc - MemoryBase) >> 2;
      if (fetch_pc >= MemoryBase && fetch_pc < MemoryBase + MemoryBytes) begin
        if (mutated_word[index]) begin
          mutated = mutated_value[index];
        end else begin
          mutated = morfuzz_mutate(
              {32'b0, genfull_corpus_tb.memory[index]}, {32'b0, fetch_pc});
          if (mutated != genfull_corpus_tb.memory[index]) begin
            mutated_value[index] = mutated;
            mutated_word[index] = 1'b1;
          end
        end
        force genfull_corpus_tb.dut.iBus_rsp_payload_data = mutated;
      end
    end else if (!mutate_enable) begin
      release genfull_corpus_tb.dut.iBus_rsp_payload_data;
    end
  end

  always @(posedge genfull_corpus_tb.clock) begin
    if (!genfull_corpus_tb.reset) begin
      if (genfull_corpus_tb.dut.CsrPlugin_interruptJump)
        morfuzz_raise_trap(genfull_corpus_tb.dut.CsrPlugin_interrupt_code);
      if (genfull_corpus_tb.dut.lastStageIsFiring) begin
        retired_pc = {32'b0, genfull_corpus_tb.dut.lastStagePc};
        if (trace_enable)
          $display("MORFUZZ TRACE pc=%016h insn=%08h wr=%0d rd=%0d val=%08h",
                   retired_pc, genfull_corpus_tb.dut.lastStageInstruction,
                   genfull_corpus_tb.dut.lastStageRegFileWrite_valid,
                   genfull_corpus_tb.dut.lastStageRegFileWrite_payload_address,
                   genfull_corpus_tb.dut.lastStageRegFileWrite_payload_data);
        if (retired_pc >= elf_start && retired_pc < elf_end) begin
          if (retired_pc >= payload_start && retired_pc < payload_end) begin
            payload_insns = payload_insns + 1;
            status = morfuzz_commit(retired_pc,
                                    genfull_corpus_tb.dut.lastStageInstruction,
                                    1);
            if (status != 0) begin
              $display("MORFUZZ MISMATCH %0d at %016h", status, retired_pc);
              $finish;
            end
            if (genfull_corpus_tb.dut.lastStageRegFileWrite_valid) begin
              automatic logic [4:0] rd =
                  genfull_corpus_tb.dut.lastStageRegFileWrite_payload_address;
              status = morfuzz_expect_write(
                  rd, retired_pc,
                  genfull_corpus_tb.dut.lastStageInstruction);
              if (status != 0) begin
                $display("MORFUZZ EXPECT ERROR %0d at %016h", status, retired_pc);
                $finish;
              end
              retired_value = {32'b0,
                               genfull_corpus_tb.dut.lastStageRegFileWrite_payload_data};
              status = morfuzz_write(
                  rd,
                  retired_value);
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
          end else begin
            status = morfuzz_commit(retired_pc,
                                    genfull_corpus_tb.dut.lastStageInstruction,
                                    0);
            if (status != 0) begin
              $display("MORFUZZ SYNC ERROR %0d at %016h", status, retired_pc);
              $finish;
            end
          end
        end
      end
    end
  end

  final $display("MORFUZZ FINAL mutations=%0d calls=%0d", morfuzz_mutations(),
                 morfuzz_mutation_calls());
endmodule

bind genfull_corpus_tb morfuzz_genfull_adapter morfuzz_adapter();
