`timescale 1ns/1ps

`define MORFUZZ_C910_CORE tb.x_soc.x_cpu_sub_system_axi.x_rv_integration_platform.x_cpu_top.x_ct_top_0.x_ct_core
`define MORFUZZ_C910_RTU `MORFUZZ_C910_CORE.x_ct_rtu_top
`define MORFUZZ_C910_IU `MORFUZZ_C910_CORE.x_ct_iu_top.x_ct_iu_rbus
`define MORFUZZ_C910_IFU `MORFUZZ_C910_CORE.x_ct_ifu_top
`define MORFUZZ_C910_PREG_FILE `MORFUZZ_C910_CORE.x_ct_idu_top.x_ct_idu_rf_prf_pregfile

module morfuzz_c910_adapter;
  import "DPI-C" function void morfuzz_init(
      input string elf, input string isa, input longint unsigned pc_offset,
      input int blind, input int synchronize_state,
      input longint unsigned payload_entry, input longint unsigned payload_end,
      input int strict_memory, input longint unsigned mem_base,
      input longint unsigned mem_size, input longint unsigned boot_addr);
  import "DPI-C" function void morfuzz_seed(input longint unsigned seed);
  import "DPI-C" function void morfuzz_set_control_flow_filter(input int enable);
  import "DPI-C" function void morfuzz_set_safe_mutation(input int enable);
  import "DPI-C" function void morfuzz_add_memory(
      input longint unsigned base, input longint unsigned size);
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

  typedef struct packed {
    logic [63:0] pc;
    logic [31:0] insn;
    logic [6:0] iid;
    logic [4:0] rd;
    logic [6:0] preg;
    logic [4:0] alloc_rd;
    logic [31:0] alloc_seq;
    logic alloc_valid;
    logic [63:0] value;
    logic [1:0] slot;
    logic suppressed;
    logic trap;
    logic [5:0] cause;
  } retirement_t;

  string elf;
  string isa;
  int blind;
  int synchronize_state;
  int mutate_enable;
  int max_payload_insns;
  int payload_insns;
  int status;
  int trace_enable;
  longint unsigned pc_offset;
  longint unsigned payload_start;
  longint unsigned payload_end;
  longint unsigned elf_start;
  longint unsigned elf_end;
  longint unsigned seed;
  longint unsigned boot_addr;
  logic [6:0] pst_iid[96];
  logic [4:0] pst_dst[96];
  logic [4:0] pst_state[96];
  logic pst_wb[96];
  retirement_t fresh_events[$], pending_events[$], fresh;
  logic [31:0] mutated;
  logic [31:0] force_value;
  logic [31:0] forced_value0;
  logic [31:0] forced_value1;
  logic [31:0] forced_value2;
  logic [72:0] forced_inst_data;
  logic [31:0] mutated_value[longint];
  logic [31:0] original_value[longint];
  bit has_mutation[longint];
  bit seen_pc[longint];
  logic [6:0] resolved_preg;
  logic [4:0] resolved_rd;
  logic [6:0] alloc_preg[128];
  logic [4:0] alloc_rd[128];
  logic [31:0] alloc_seq[128];
  logic alloc_valid[128];
  logic [31:0] wb_seq[128];
  logic [63:0] wb_value[128];
  logic [31:0] wb_hist_seq[128][0:7];
  logic [63:0] wb_hist_value[128][0:7];
  logic [31:0] seq_counter = 0;
  bit inst0_forced = 0;
  bit inst1_forced = 0;
  bit inst2_forced = 0;
  integer clear_index;
  integer hist_index;
  bit found_writeback;

  function automatic logic writes_gpr(input logic [31:0] instruction);
    case (instruction[6:0])
      7'h03, 7'h13, 7'h17, 7'h1b, 7'h2f, 7'h33, 7'h37, 7'h3b,
      7'h67, 7'h6f: writes_gpr = 1'b1;
      7'h73: writes_gpr = instruction[14:12] != 3'b000;
      default: writes_gpr = 1'b0;
    endcase
  endfunction

  initial force `MORFUZZ_C910_CORE.cp0_idu_rob_fold_disable = 1'b1;

  function automatic logic [63:0] preg_value(input logic [6:0] preg);
    case (preg)
      7'd0: preg_value = 64'b0;
      7'd1: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg1.reg_dout;
      7'd2: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg2.reg_dout;
      7'd3: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg3.reg_dout;
      7'd4: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg4.reg_dout;
      7'd5: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg5.reg_dout;
      7'd6: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg6.reg_dout;
      7'd7: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg7.reg_dout;
      7'd8: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg8.reg_dout;
      7'd9: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg9.reg_dout;
      7'd10: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg10.reg_dout;
      7'd11: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg11.reg_dout;
      7'd12: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg12.reg_dout;
      7'd13: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg13.reg_dout;
      7'd14: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg14.reg_dout;
      7'd15: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg15.reg_dout;
      7'd16: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg16.reg_dout;
      7'd17: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg17.reg_dout;
      7'd18: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg18.reg_dout;
      7'd19: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg19.reg_dout;
      7'd20: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg20.reg_dout;
      7'd21: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg21.reg_dout;
      7'd22: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg22.reg_dout;
      7'd23: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg23.reg_dout;
      7'd24: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg24.reg_dout;
      7'd25: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg25.reg_dout;
      7'd26: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg26.reg_dout;
      7'd27: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg27.reg_dout;
      7'd28: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg28.reg_dout;
      7'd29: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg29.reg_dout;
      7'd30: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg30.reg_dout;
      7'd31: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg31.reg_dout;
      7'd32: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg32.reg_dout;
      7'd33: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg33.reg_dout;
      7'd34: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg34.reg_dout;
      7'd35: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg35.reg_dout;
      7'd36: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg36.reg_dout;
      7'd37: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg37.reg_dout;
      7'd38: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg38.reg_dout;
      7'd39: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg39.reg_dout;
      7'd40: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg40.reg_dout;
      7'd41: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg41.reg_dout;
      7'd42: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg42.reg_dout;
      7'd43: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg43.reg_dout;
      7'd44: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg44.reg_dout;
      7'd45: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg45.reg_dout;
      7'd46: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg46.reg_dout;
      7'd47: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg47.reg_dout;
      7'd48: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg48.reg_dout;
      7'd49: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg49.reg_dout;
      7'd50: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg50.reg_dout;
      7'd51: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg51.reg_dout;
      7'd52: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg52.reg_dout;
      7'd53: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg53.reg_dout;
      7'd54: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg54.reg_dout;
      7'd55: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg55.reg_dout;
      7'd56: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg56.reg_dout;
      7'd57: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg57.reg_dout;
      7'd58: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg58.reg_dout;
      7'd59: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg59.reg_dout;
      7'd60: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg60.reg_dout;
      7'd61: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg61.reg_dout;
      7'd62: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg62.reg_dout;
      7'd63: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg63.reg_dout;
      7'd64: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg64.reg_dout;
      7'd65: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg65.reg_dout;
      7'd66: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg66.reg_dout;
      7'd67: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg67.reg_dout;
      7'd68: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg68.reg_dout;
      7'd69: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg69.reg_dout;
      7'd70: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg70.reg_dout;
      7'd71: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg71.reg_dout;
      7'd72: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg72.reg_dout;
      7'd73: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg73.reg_dout;
      7'd74: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg74.reg_dout;
      7'd75: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg75.reg_dout;
      7'd76: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg76.reg_dout;
      7'd77: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg77.reg_dout;
      7'd78: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg78.reg_dout;
      7'd79: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg79.reg_dout;
      7'd80: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg80.reg_dout;
      7'd81: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg81.reg_dout;
      7'd82: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg82.reg_dout;
      7'd83: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg83.reg_dout;
      7'd84: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg84.reg_dout;
      7'd85: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg85.reg_dout;
      7'd86: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg86.reg_dout;
      7'd87: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg87.reg_dout;
      7'd88: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg88.reg_dout;
      7'd89: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg89.reg_dout;
      7'd90: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg90.reg_dout;
      7'd91: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg91.reg_dout;
      7'd92: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg92.reg_dout;
      7'd93: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg93.reg_dout;
      7'd94: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg94.reg_dout;
      7'd95: preg_value = `MORFUZZ_C910_PREG_FILE.x_ct_idu_rf_prf_preg95.reg_dout;
      default: preg_value = 64'b0;
    endcase
  endfunction

`define MORFUZZ_C910_PST_ENTRY(N) \
  assign pst_iid[N] = `MORFUZZ_C910_RTU.x_ct_rtu_pst_preg.x_ct_rtu_pst_entry_preg``N``.iid; \
  assign pst_dst[N] = `MORFUZZ_C910_RTU.x_ct_rtu_pst_preg.x_ct_rtu_pst_entry_preg``N``.dst_reg; \
  assign pst_state[N] = `MORFUZZ_C910_RTU.x_ct_rtu_pst_preg.x_ct_rtu_pst_entry_preg``N``.lifecycle_cur_state; \
  assign pst_wb[N] = `MORFUZZ_C910_RTU.x_ct_rtu_pst_preg.x_ct_rtu_pst_entry_preg``N``.wb_cur_state;

  `MORFUZZ_C910_PST_ENTRY(1)
  `MORFUZZ_C910_PST_ENTRY(2)
  `MORFUZZ_C910_PST_ENTRY(3)
  `MORFUZZ_C910_PST_ENTRY(4)
  `MORFUZZ_C910_PST_ENTRY(5)
  `MORFUZZ_C910_PST_ENTRY(6)
  `MORFUZZ_C910_PST_ENTRY(7)
  `MORFUZZ_C910_PST_ENTRY(8)
  `MORFUZZ_C910_PST_ENTRY(9)
  `MORFUZZ_C910_PST_ENTRY(10)
  `MORFUZZ_C910_PST_ENTRY(11)
  `MORFUZZ_C910_PST_ENTRY(12)
  `MORFUZZ_C910_PST_ENTRY(13)
  `MORFUZZ_C910_PST_ENTRY(14)
  `MORFUZZ_C910_PST_ENTRY(15)
  `MORFUZZ_C910_PST_ENTRY(16)
  `MORFUZZ_C910_PST_ENTRY(17)
  `MORFUZZ_C910_PST_ENTRY(18)
  `MORFUZZ_C910_PST_ENTRY(19)
  `MORFUZZ_C910_PST_ENTRY(20)
  `MORFUZZ_C910_PST_ENTRY(21)
  `MORFUZZ_C910_PST_ENTRY(22)
  `MORFUZZ_C910_PST_ENTRY(23)
  `MORFUZZ_C910_PST_ENTRY(24)
  `MORFUZZ_C910_PST_ENTRY(25)
  `MORFUZZ_C910_PST_ENTRY(26)
  `MORFUZZ_C910_PST_ENTRY(27)
  `MORFUZZ_C910_PST_ENTRY(28)
  `MORFUZZ_C910_PST_ENTRY(29)
  `MORFUZZ_C910_PST_ENTRY(30)
  `MORFUZZ_C910_PST_ENTRY(31)
  `MORFUZZ_C910_PST_ENTRY(32)
  `MORFUZZ_C910_PST_ENTRY(33)
  `MORFUZZ_C910_PST_ENTRY(34)
  `MORFUZZ_C910_PST_ENTRY(35)
  `MORFUZZ_C910_PST_ENTRY(36)
  `MORFUZZ_C910_PST_ENTRY(37)
  `MORFUZZ_C910_PST_ENTRY(38)
  `MORFUZZ_C910_PST_ENTRY(39)
  `MORFUZZ_C910_PST_ENTRY(40)
  `MORFUZZ_C910_PST_ENTRY(41)
  `MORFUZZ_C910_PST_ENTRY(42)
  `MORFUZZ_C910_PST_ENTRY(43)
  `MORFUZZ_C910_PST_ENTRY(44)
  `MORFUZZ_C910_PST_ENTRY(45)
  `MORFUZZ_C910_PST_ENTRY(46)
  `MORFUZZ_C910_PST_ENTRY(47)
  `MORFUZZ_C910_PST_ENTRY(48)
  `MORFUZZ_C910_PST_ENTRY(49)
  `MORFUZZ_C910_PST_ENTRY(50)
  `MORFUZZ_C910_PST_ENTRY(51)
  `MORFUZZ_C910_PST_ENTRY(52)
  `MORFUZZ_C910_PST_ENTRY(53)
  `MORFUZZ_C910_PST_ENTRY(54)
  `MORFUZZ_C910_PST_ENTRY(55)
  `MORFUZZ_C910_PST_ENTRY(56)
  `MORFUZZ_C910_PST_ENTRY(57)
  `MORFUZZ_C910_PST_ENTRY(58)
  `MORFUZZ_C910_PST_ENTRY(59)
  `MORFUZZ_C910_PST_ENTRY(60)
  `MORFUZZ_C910_PST_ENTRY(61)
  `MORFUZZ_C910_PST_ENTRY(62)
  `MORFUZZ_C910_PST_ENTRY(63)
  `MORFUZZ_C910_PST_ENTRY(64)
  `MORFUZZ_C910_PST_ENTRY(65)
  `MORFUZZ_C910_PST_ENTRY(66)
  `MORFUZZ_C910_PST_ENTRY(67)
  `MORFUZZ_C910_PST_ENTRY(68)
  `MORFUZZ_C910_PST_ENTRY(69)
  `MORFUZZ_C910_PST_ENTRY(70)
  `MORFUZZ_C910_PST_ENTRY(71)
  `MORFUZZ_C910_PST_ENTRY(72)
  `MORFUZZ_C910_PST_ENTRY(73)
  `MORFUZZ_C910_PST_ENTRY(74)
  `MORFUZZ_C910_PST_ENTRY(75)
  `MORFUZZ_C910_PST_ENTRY(76)
  `MORFUZZ_C910_PST_ENTRY(77)
  `MORFUZZ_C910_PST_ENTRY(78)
  `MORFUZZ_C910_PST_ENTRY(79)
  `MORFUZZ_C910_PST_ENTRY(80)
  `MORFUZZ_C910_PST_ENTRY(81)
  `MORFUZZ_C910_PST_ENTRY(82)
  `MORFUZZ_C910_PST_ENTRY(83)
  `MORFUZZ_C910_PST_ENTRY(84)
  `MORFUZZ_C910_PST_ENTRY(85)
  `MORFUZZ_C910_PST_ENTRY(86)
  `MORFUZZ_C910_PST_ENTRY(87)
  `MORFUZZ_C910_PST_ENTRY(88)
  `MORFUZZ_C910_PST_ENTRY(89)
  `MORFUZZ_C910_PST_ENTRY(90)
  `MORFUZZ_C910_PST_ENTRY(91)
  `MORFUZZ_C910_PST_ENTRY(92)
  `MORFUZZ_C910_PST_ENTRY(93)
  `MORFUZZ_C910_PST_ENTRY(94)
  `MORFUZZ_C910_PST_ENTRY(95)

  function automatic void lookup_pst(input logic [6:0] iid,
                                     input logic [4:0] rd_field,
                                     output logic [6:0] preg,
                                     output logic [4:0] rd);
    integer index;
    begin
      preg = 7'd0;
      rd = 5'd0;
      for (index = 1; index < 96; index = index + 1) begin
        if (pst_iid[index] == iid && pst_dst[index] == rd_field &&
            preg == 0) begin
          preg = index[6:0];
          rd = rd_field;
        end
      end
    end
  endfunction

  task automatic retire(input logic enabled, input logic [39:0] pc,
                        input int slot, input logic exception);
    retirement_t entry;
    logic [31:0] pat_word;

    if (enabled && pc < 40'h40000 && pc[1:0] == 2'b0 &&
        pc >= elf_start[39:0]) begin
      pat_word = tb.mem_inst_temp[pc[17:2]];
      entry.pc = {24'b0, pc};
      entry.insn = {pat_word[7:0], pat_word[15:8], pat_word[23:16], pat_word[31:24]};
      if (has_mutation[{24'b0, pc}])
        entry.insn = mutated_value[{24'b0, pc}];
      case (slot)
        0: entry.iid = `MORFUZZ_C910_RTU.rob_pst_retire_inst0_iid;
        1: entry.iid = `MORFUZZ_C910_RTU.rob_pst_retire_inst1_iid;
        default: entry.iid = `MORFUZZ_C910_RTU.rob_pst_retire_inst2_iid;
      endcase
      entry.rd = writes_gpr(entry.insn) ? entry.insn[11:7] : 5'd0;
      entry.preg = alloc_preg[entry.iid];
      entry.alloc_rd = alloc_rd[entry.iid];
      entry.alloc_seq = alloc_seq[entry.iid];
      entry.alloc_valid = alloc_valid[entry.iid];
      alloc_valid[entry.iid] = 1'b0;
      entry.value = 0;
      entry.slot = slot[1:0];
      entry.suppressed = exception;
      entry.trap = 1'b0;
      entry.cause = 6'd0;
      fresh_events.push_back(entry);
    end
  endtask

  task automatic trap_event(input logic [39:0] pc, input logic [5:0] cause);
    retirement_t entry;
    logic [31:0] pat_word;
    if (pc < 40'h40000 && pc >= elf_start[39:0]) begin
      pat_word = tb.mem_inst_temp[pc[17:2]];
      entry.pc = {24'b0, pc};
      entry.insn = {pat_word[7:0], pat_word[15:8], pat_word[23:16], pat_word[31:24]};
      if (has_mutation[{24'b0, pc}])
        entry.insn = mutated_value[{24'b0, pc}];
      entry.iid = 7'd0;
      entry.rd = 5'd0;
      entry.preg = 7'd0;
      entry.value = 64'd0;
      entry.slot = 2'd0;
      entry.suppressed = 1'b1;
      entry.preg = 7'd0;
      entry.alloc_rd = 5'd0;
      entry.alloc_seq = 32'd0;
      entry.trap = 1'b1;
      entry.cause = cause;
      fresh_events.push_back(entry);
    end
  endtask

  task automatic capture_alloc(input logic vld, input logic [6:0] iid,
                               input logic [6:0] preg, input logic [4:0] rd);
    if (vld) begin
      alloc_preg[iid] = preg;
      alloc_rd[iid] = rd;
      alloc_seq[iid] = seq_counter;
      alloc_valid[iid] = 1'b1;
    end
  endtask

  task automatic capture_wb(input logic vld, input logic [6:0] preg,
                            input logic [63:0] data);
    if (vld && preg != 0) begin
      for (hist_index = 7; hist_index > 0; hist_index = hist_index - 1) begin
        wb_hist_seq[preg][hist_index] = wb_hist_seq[preg][hist_index - 1];
        wb_hist_value[preg][hist_index] =
            wb_hist_value[preg][hist_index - 1];
      end
      wb_hist_seq[preg][0] = seq_counter;
      wb_hist_value[preg][0] = data;
    end
  endtask

  task automatic commit_event(input retirement_t ret);
    begin
      if (ret.trap) begin
        status = morfuzz_trap(ret.pc, {26'b0, ret.cause}, ret.insn);
        if (status != 0) begin
          $display("MORFUZZ TRAP ERROR %0d at %016h", status, ret.pc);
          $finish;
        end
        if (ret.pc >= payload_start && ret.pc < payload_end) begin
          payload_insns = payload_insns + 1;
          if (payload_insns >= max_payload_insns) begin
            $display("MORFUZZ DONE instructions=%0d mutations=%0d calls=%0d",
                     payload_insns, morfuzz_mutations(), morfuzz_mutation_calls());
            $finish;
          end
        end
      end else
      if (ret.pc >= payload_start && ret.pc < payload_end) begin
        payload_insns = payload_insns + 1;
        status = morfuzz_commit(ret.pc, ret.insn, 1);
        if (status != 0) begin
          $display("MORFUZZ MISMATCH %0d at %016h", status, ret.pc);
          $finish;
        end
        if (ret.rd != 0) begin
          status = morfuzz_expect_write(ret.rd, ret.pc, ret.insn);
          if (status != 0) begin
            $display("MORFUZZ EXPECT ERROR %0d at %016h", status, ret.pc);
            $finish;
          end
          status = morfuzz_write(ret.rd, ret.value);
          if (status != 0) begin
            $display("MORFUZZ WRITEBACK ERROR %0d at %016h", status, ret.pc);
            $finish;
          end
        end
        if (payload_insns >= max_payload_insns) begin
          $display("MORFUZZ DONE instructions=%0d mutations=%0d calls=%0d",
                   payload_insns, morfuzz_mutations(), morfuzz_mutation_calls());
          $finish;
        end
      end else if (ret.pc >= elf_start && ret.pc < elf_end) begin
        status = morfuzz_commit(ret.pc, ret.insn, 0);
        if (status != 0) begin
          $display("MORFUZZ SYNC ERROR %0d at %016h", status, ret.pc);
          $finish;
        end
      end
    end
  endtask

  initial begin
    if (!$value$plusargs("morfuzz_elf=%s", elf)) $fatal(1, "missing +morfuzz_elf");
    if (!$value$plusargs("morfuzz_isa=%s", isa)) isa = "rv64imac_zicsr_zifencei";
    if (!$value$plusargs("morfuzz_pc_offset=%h", pc_offset)) pc_offset = 0;
    if (!$value$plusargs("morfuzz_blind=%d", blind)) blind = 1;
    if (!$value$plusargs("morfuzz_sync=%d", synchronize_state)) synchronize_state = 1;
    if (!$value$plusargs("morfuzz_payload_start=%h", payload_start))
      $fatal(1, "missing +morfuzz_payload_start");
    if (!$value$plusargs("morfuzz_payload_end=%h", payload_end))
      $fatal(1, "missing +morfuzz_payload_end");
    if (!$value$plusargs("morfuzz_elf_start=%h", elf_start)) elf_start = 0;
    if (!$value$plusargs("morfuzz_elf_end=%h", elf_end)) elf_end = 64'h40000;
    if (!$value$plusargs("morfuzz_mutate=%d", mutate_enable)) mutate_enable = 1;
    if (!$value$plusargs("morfuzz_max_payload_insns=%d", max_payload_insns))
      max_payload_insns = 2000;
    if (!$value$plusargs("morfuzz_seed=%d", seed)) seed = 1;
    trace_enable = $test$plusargs("morfuzz_trace");
    payload_insns = 0;
    if (!$value$plusargs("morfuzz_boot=%h", boot_addr))
      boot_addr = 64'h4000;
    morfuzz_add_memory(64'h0000_4000, 64'h0000_c000);
    morfuzz_add_memory(64'h0004_0000, 64'h0004_0000);
    morfuzz_init(elf, isa, pc_offset, blind, synchronize_state, payload_start,
                 payload_end, 0, 0, 0, boot_addr);
    morfuzz_seed(seed);
    morfuzz_set_control_flow_filter(1);
    morfuzz_set_safe_mutation(1);
  end

  always @(posedge `MORFUZZ_C910_RTU.forever_cpuclk) begin
    if (!`MORFUZZ_C910_RTU.cpurst_b) begin
      fresh_events.delete();
      pending_events.delete();
      for (clear_index = 0; clear_index < 128; clear_index = clear_index + 1) begin
        alloc_preg[clear_index] = 7'd0;
        alloc_rd[clear_index] = 5'd0;
        alloc_seq[clear_index] = 32'd0;
        alloc_valid[clear_index] = 1'b0;
        wb_seq[clear_index] = 32'd0;
        wb_value[clear_index] = 64'd0;
        for (hist_index = 0; hist_index < 8; hist_index = hist_index + 1) begin
          wb_hist_seq[clear_index][hist_index] = 32'd0;
          wb_hist_value[clear_index][hist_index] = 64'd0;
        end
      end
      seq_counter = 32'd0;
    end else begin
      seq_counter = seq_counter + 32'd1;
      capture_wb(`MORFUZZ_C910_IU.iu_idu_ex2_pipe0_wb_preg_vld,
                 `MORFUZZ_C910_IU.iu_idu_ex2_pipe0_wb_preg_dup0,
                 `MORFUZZ_C910_IU.iu_idu_ex2_pipe0_wb_preg_data);
      capture_wb(`MORFUZZ_C910_IU.iu_idu_ex2_pipe1_wb_preg_vld,
                 `MORFUZZ_C910_IU.iu_idu_ex2_pipe1_wb_preg_dup0,
                 `MORFUZZ_C910_IU.iu_idu_ex2_pipe1_wb_preg_data);
      capture_wb(`MORFUZZ_C910_CORE.x_ct_lsu_top.lsu_idu_wb_pipe3_wb_preg_vld,
                 `MORFUZZ_C910_CORE.x_ct_lsu_top.lsu_idu_wb_pipe3_wb_preg_dup0,
                 `MORFUZZ_C910_CORE.x_ct_lsu_top.lsu_idu_wb_pipe3_wb_preg_data);
      if (trace_enable)
        $display("MORFUZZ RET v=%b%b%b pc=%016h,%016h,%016h iid=%0d,%0d,%0d upd=%0d,%0d,%0d",
                 `MORFUZZ_C910_RTU.rtu_pad_retire0,
                 `MORFUZZ_C910_RTU.rtu_pad_retire1,
                 `MORFUZZ_C910_RTU.rtu_pad_retire2,
                 `MORFUZZ_C910_RTU.rtu_pad_retire0_pc,
                 `MORFUZZ_C910_RTU.rtu_pad_retire1_pc,
                 `MORFUZZ_C910_RTU.rtu_pad_retire2_pc,
                 `MORFUZZ_C910_RTU.rob_pst_retire_inst0_iid,
                 `MORFUZZ_C910_RTU.rob_pst_retire_inst1_iid,
                 `MORFUZZ_C910_RTU.rob_pst_retire_inst2_iid,
                 `MORFUZZ_C910_RTU.rob_pst_retire_inst0_iid_updt_val,
                 `MORFUZZ_C910_RTU.rob_pst_retire_inst1_iid_updt_val,
                 `MORFUZZ_C910_RTU.rob_pst_retire_inst2_iid_updt_val);
      if (`MORFUZZ_C910_RTU.rtu_cp0_expt_vld &&
          !`MORFUZZ_C910_RTU.rtu_yy_xx_expt_vec[5])
        trap_event(`MORFUZZ_C910_RTU.rtu_pad_retire0_pc,
                   `MORFUZZ_C910_RTU.rtu_yy_xx_expt_vec);
      else
        retire(`MORFUZZ_C910_RTU.rtu_pad_retire0,
               `MORFUZZ_C910_RTU.rtu_pad_retire0_pc, 0, 1'b0);
      if (`MORFUZZ_C910_RTU.rtu_cp0_expt_vld &&
          `MORFUZZ_C910_RTU.rtu_yy_xx_expt_vec[5])
        trap_event(`MORFUZZ_C910_RTU.rtu_pad_retire0_pc,
                   `MORFUZZ_C910_RTU.rtu_yy_xx_expt_vec);
      retire(`MORFUZZ_C910_RTU.rtu_pad_retire1, `MORFUZZ_C910_RTU.rtu_pad_retire1_pc,
             1, 1'b0);
      retire(`MORFUZZ_C910_RTU.rtu_pad_retire2, `MORFUZZ_C910_RTU.rtu_pad_retire2_pc,
             2, 1'b0);
      capture_alloc(`MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst0_preg_vld,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst0_preg_iid,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst0_preg,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst0_dst_reg);
      capture_alloc(`MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst1_preg_vld,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst1_preg_iid,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst1_preg,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst1_dst_reg);
      capture_alloc(`MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst2_preg_vld,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst2_preg_iid,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst2_preg,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst2_dst_reg);
      capture_alloc(`MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst3_preg_vld,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst3_preg_iid,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst3_preg,
                    `MORFUZZ_C910_RTU.idu_rtu_pst_dis_inst3_dst_reg);
    end
  end

  always @(negedge `MORFUZZ_C910_RTU.forever_cpuclk) begin
    if (inst0_forced || inst1_forced || inst2_forced) begin
      if (inst0_forced)
        release `MORFUZZ_C910_IFU.ifu_idu_ib_inst0_data[31:0];
      if (inst1_forced)
        release `MORFUZZ_C910_IFU.ifu_idu_ib_inst1_data[31:0];
      if (inst2_forced)
        release `MORFUZZ_C910_IFU.ifu_idu_ib_inst2_data[31:0];
      inst0_forced = 1'b0;
      inst1_forced = 1'b0;
      inst2_forced = 1'b0;
      #0;
    end
    if (mutate_enable && `MORFUZZ_C910_RTU.cpurst_b) begin
      if (`MORFUZZ_C910_IFU.ifu_idu_ib_inst0_vld &&
          !`MORFUZZ_C910_IFU.ifu_idu_ib_inst0_data[32]) begin
        automatic logic [63:0] fetch_pc =
            {49'b0, `MORFUZZ_C910_IFU.ifu_idu_ib_inst0_data[63:49], 1'b0};
        if (!seen_pc[fetch_pc]) begin
          seen_pc[fetch_pc] = 1'b1;
          original_value[fetch_pc] =
              `MORFUZZ_C910_IFU.ifu_idu_ib_inst0_data[31:0];
          mutated =
              morfuzz_mutate({32'b0, original_value[fetch_pc]}, fetch_pc);
          if (mutated != original_value[fetch_pc]) begin
            mutated_value[fetch_pc] = mutated;
            has_mutation[fetch_pc] = 1'b1;
          end
        end
        if (has_mutation[fetch_pc]) begin
          forced_value0 = mutated_value[fetch_pc];
          force `MORFUZZ_C910_IFU.ifu_idu_ib_inst0_data[31:0] = forced_value0;
          inst0_forced = 1'b1;
        end
      end
      if (`MORFUZZ_C910_IFU.ifu_idu_ib_inst1_vld &&
          !`MORFUZZ_C910_IFU.ifu_idu_ib_inst1_data[32]) begin
        automatic logic [63:0] fetch_pc =
            {49'b0, `MORFUZZ_C910_IFU.ifu_idu_ib_inst1_data[63:49], 1'b0};
        if (!seen_pc[fetch_pc]) begin
          seen_pc[fetch_pc] = 1'b1;
          original_value[fetch_pc] =
              `MORFUZZ_C910_IFU.ifu_idu_ib_inst1_data[31:0];
          mutated =
              morfuzz_mutate({32'b0, original_value[fetch_pc]}, fetch_pc);
          if (mutated != original_value[fetch_pc]) begin
            mutated_value[fetch_pc] = mutated;
            has_mutation[fetch_pc] = 1'b1;
          end
        end
        if (has_mutation[fetch_pc]) begin
          forced_value1 = mutated_value[fetch_pc];
          force `MORFUZZ_C910_IFU.ifu_idu_ib_inst1_data[31:0] = forced_value1;
          inst1_forced = 1'b1;
        end
      end
      if (`MORFUZZ_C910_IFU.ifu_idu_ib_inst2_vld &&
          !`MORFUZZ_C910_IFU.ifu_idu_ib_inst2_data[32]) begin
        automatic logic [63:0] fetch_pc =
            {49'b0, `MORFUZZ_C910_IFU.ifu_idu_ib_inst2_data[63:49], 1'b0};
        if (!seen_pc[fetch_pc]) begin
          seen_pc[fetch_pc] = 1'b1;
          original_value[fetch_pc] =
              `MORFUZZ_C910_IFU.ifu_idu_ib_inst2_data[31:0];
          mutated =
              morfuzz_mutate({32'b0, original_value[fetch_pc]}, fetch_pc);
          if (mutated != original_value[fetch_pc]) begin
            mutated_value[fetch_pc] = mutated;
            has_mutation[fetch_pc] = 1'b1;
          end
        end
        if (has_mutation[fetch_pc]) begin
          forced_value2 = mutated_value[fetch_pc];
          force `MORFUZZ_C910_IFU.ifu_idu_ib_inst2_data[31:0] = forced_value2;
          inst2_forced = 1'b1;
        end
      end
    end

    while (fresh_events.size() != 0)
      pending_events.push_back(fresh_events.pop_front());

    while (pending_events.size() != 0) begin
      fresh = pending_events[0];
      if (trace_enable && !fresh.suppressed && fresh.rd != 0 &&
          (!fresh.alloc_valid || fresh.alloc_rd != fresh.rd ||
           fresh.alloc_seq == 0))
        $display("MORFUZZ RD MISMATCH pc=%016h insn_rd=%0d alloc_rd=%0d iid=%0d valid=%0d seq=%0d",
                 fresh.pc, fresh.rd, fresh.alloc_rd, fresh.iid,
                 fresh.alloc_valid, fresh.alloc_seq);
      if (!fresh.suppressed && fresh.rd != 0) begin
        if (!fresh.alloc_valid || fresh.alloc_rd != fresh.rd || fresh.preg == 0 ||
            fresh.alloc_seq == 0)
          fresh.rd = 5'd0;
        else begin
          found_writeback = 1'b0;
          for (hist_index = 7; hist_index >= 0; hist_index = hist_index - 1) begin
            if (!found_writeback &&
                wb_hist_seq[fresh.preg][hist_index] > fresh.alloc_seq) begin
              fresh.value = wb_hist_value[fresh.preg][hist_index];
              found_writeback = 1'b1;
            end
          end
          if (!found_writeback)
            break;
        end
      end
      pending_events.pop_front();
      if (trace_enable)
        $display("MORFUZZ TRACE pc=%016h insn=%08h iid=%0d rd=%0d preg=%0d alloc=%0d:%0d:%0d val=%016h",
                 fresh.pc, fresh.insn, fresh.iid, fresh.rd, fresh.preg,
                 fresh.alloc_valid, fresh.alloc_rd, fresh.alloc_seq,
                 fresh.value);
      commit_event(fresh);
    end
  end

  final $display("MORFUZZ FINAL mutations=%0d calls=%0d", morfuzz_mutations(),
                 morfuzz_mutation_calls());
endmodule

bind tb morfuzz_c910_adapter morfuzz_adapter();

`undef MORFUZZ_C910_CORE
`undef MORFUZZ_C910_RTU
`undef MORFUZZ_C910_IU
`undef MORFUZZ_C910_IFU
