`timescale 1ns/1ps

`define MORFUZZ_ROCKET_IBUF \
  TestDriver.testHarness.ldut.tile_prci_domain.element_reset_domain_rockettile.core.ibuf
`define MORFUZZ_ROCKET_CORE \
  TestDriver.testHarness.ldut.tile_prci_domain.element_reset_domain_rockettile.core

module morfuzz_rocket_adapter;
  import "DPI-C" function void morfuzz_init(
      input string elf, input string isa, input longint unsigned pc_offset,
      input int blind, input int synchronize_state,
      input longint unsigned payload_entry, input longint unsigned payload_end,
      input int strict_memory, input longint unsigned mem_base,
      input longint unsigned mem_size, input longint unsigned boot_addr);
  import "DPI-C" function longint unsigned morfuzz_mutate(
      input longint unsigned instruction, input longint unsigned pc);
  import "DPI-C" function void morfuzz_seed(input longint unsigned seed);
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

  string elf;
  string isa;
  int blind;
  int synchronize_state;
  int strict_memory;
  int mutate_enable;
  int max_rounds;
  int rounds;
  int max_payload_insns;
  int payload_insns;
  int status;
  int trace_enable;
  longint unsigned seed;
  longint unsigned pc_offset;
  longint unsigned payload_start;
  longint unsigned payload_end;
  longint unsigned elf_start;
  longint unsigned elf_end;
  logic [31:0] mutated;
  logic [31:0] original;
  logic [31:0] force_value;
  logic [31:0] mutated_value[longint];
  logic [31:0] original_value[longint];
  bit has_mutation[longint];
  bit seen_pc[longint];
  logic [63:0] retired_pc;
  logic [63:0] retired_value;

  initial begin
    if (!$value$plusargs("morfuzz_elf=%s", elf)) begin
      $display("MORFUZZ missing +morfuzz_elf");
      $fatal(1);
    end
    if (!$value$plusargs("morfuzz_isa=%s", isa))
      isa = "rv64imac_zicsr_zifencei";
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
      elf_start = 0;
    if (!$value$plusargs("morfuzz_elf_end=%h", elf_end))
      elf_end = ~0;
    if (!$value$plusargs("morfuzz_mutate=%d", mutate_enable))
      mutate_enable = 1;
    if (!$value$plusargs("morfuzz_seed=%d", seed))
      seed = 1;
    if (!$value$plusargs("morfuzz_max_payload_insns=%d", max_payload_insns))
      max_payload_insns = 2000;
    trace_enable = $test$plusargs("morfuzz_trace");
    rounds = 0;
    payload_insns = 0;
    morfuzz_init(elf, isa, pc_offset, blind, synchronize_state, payload_start,
                 payload_end, strict_memory, 0, 0, 32'h80000000);
    morfuzz_seed(seed);
    morfuzz_set_safe_mutation(2);
  end

  always @(negedge TestDriver.clock) begin
    if (mutate_enable && !TestDriver.reset &&
        `MORFUZZ_ROCKET_IBUF.io_inst_0_valid) begin
      automatic logic [63:0] fetch_pc =
          {{24{`MORFUZZ_ROCKET_IBUF.io_pc[39]}}, `MORFUZZ_ROCKET_IBUF.io_pc};
      if (!seen_pc[fetch_pc]) begin
        seen_pc[fetch_pc] = 1'b1;
        original_value[fetch_pc] =
            (`MORFUZZ_ROCKET_IBUF.icData & `MORFUZZ_ROCKET_IBUF.icMask) |
            (`MORFUZZ_ROCKET_IBUF.buf_data & ~`MORFUZZ_ROCKET_IBUF.icMask);
        mutated = morfuzz_mutate({32'b0, original_value[fetch_pc]}, fetch_pc);
        if (mutated != original_value[fetch_pc]) begin
          mutated_value[fetch_pc] = mutated;
          has_mutation[fetch_pc] = 1'b1;
        end
      end
      if (has_mutation[fetch_pc]) begin
        force_value = mutated_value[fetch_pc];
        force `MORFUZZ_ROCKET_IBUF.inst = force_value;
      end else begin
        release `MORFUZZ_ROCKET_IBUF.inst;
      end
    end
  end

  always @(posedge TestDriver.clock) begin
    if (!TestDriver.reset) begin
      if (`MORFUZZ_ROCKET_CORE.coreMonitorBundle_valid) begin
        if (`MORFUZZ_ROCKET_CORE.csr.io_trace_0_interrupt)
          morfuzz_raise_trap(`MORFUZZ_ROCKET_CORE.csr.io_trace_0_cause);
        retired_pc = `MORFUZZ_ROCKET_CORE.coreMonitorBundle_pc;
        if (trace_enable)
          $display("MORFUZZ TRACE pc=%016h insn=%08h wr=%0d rd=%0d val=%016h",
                   retired_pc, `MORFUZZ_ROCKET_CORE.coreMonitorBundle_inst,
                   `MORFUZZ_ROCKET_CORE.coreMonitorBundle_wrenx,
                   `MORFUZZ_ROCKET_CORE.coreMonitorBundle_wrdst,
                   `MORFUZZ_ROCKET_CORE.coreMonitorBundle_wrdata);
        if (retired_pc >= elf_start && retired_pc < elf_end) begin
          if (retired_pc >= payload_start && retired_pc < payload_end) begin
            payload_insns = payload_insns + 1;
            status = morfuzz_commit(
                retired_pc, `MORFUZZ_ROCKET_CORE.coreMonitorBundle_inst, 1);
            if (status != 0) begin
              $display("MORFUZZ MISMATCH %0d at %016h", status, retired_pc);
              $finish;
            end
            if (`MORFUZZ_ROCKET_CORE.coreMonitorBundle_wrenx) begin
              automatic logic [4:0] rd =
                  `MORFUZZ_ROCKET_CORE.coreMonitorBundle_wrdst;
              status = morfuzz_expect_write(
                  rd, retired_pc,
                  `MORFUZZ_ROCKET_CORE.coreMonitorBundle_inst);
              if (status != 0) begin
                $display("MORFUZZ EXPECT ERROR %0d at %016h", status, retired_pc);
                $finish;
              end
              retired_value = `MORFUZZ_ROCKET_CORE.coreMonitorBundle_wrdata;
              status = morfuzz_write(rd, retired_value);
              if (status != 0) begin
                $display("MORFUZZ WRITEBACK ERROR %0d at %016h", status, retired_pc);
              $finish;
              end
            end
            if (payload_insns >= max_payload_insns) begin
              $display("MORFUZZ DONE instructions=%0d mutations=%0d",
                       payload_insns, morfuzz_mutations());
              $finish;
            end
          end else begin
            status = morfuzz_commit(
                retired_pc, `MORFUZZ_ROCKET_CORE.coreMonitorBundle_inst, 0);
            if (status != 0) begin
              $display("MORFUZZ SYNC ERROR %0d at %016h", status, retired_pc);
              $finish;
            end
          end
        end
      end

    end
  end

  final $display("MORFUZZ FINAL mutations=%0d", morfuzz_mutations());
endmodule

bind TestDriver morfuzz_rocket_adapter morfuzz_adapter();

`undef MORFUZZ_ROCKET_IBUF
`undef MORFUZZ_ROCKET_CORE
