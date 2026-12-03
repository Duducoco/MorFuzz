`include "tb_defines.v"

module precov_e603_trace;
    wire [4:0] rd = `CPU_CORE_WRAPPER.trace_instr[11:7];
    wire first = `EXU.rf_wbck_ena1 && `EXU.rf_wbck_rdidx1 == rd;
    wire second = `EXU.rf_wbck_ena2 && `EXU.rf_wbck_rdidx2 == rd;
    wire third = `EXU.rf_wbck_ena3 && `EXU.rf_wbck_rdidx3 == rd;
    wire [63:0] value = first ? `EXU.rf_wbck_wdat1 :
                        second ? `EXU.rf_wbck_wdat2 : `EXU.rf_wbck_wdat3;

    precov_monitor trace_monitor (
        .clock(`CPU_CORE_WRAPPER.core_clk_aon),
        .reset(!`CPU_CORE_WRAPPER.core_reset_n),
        .valid(`CPU_CORE_WRAPPER.trace_cmt_ena && !`CPU_CORE_WRAPPER.trace_iexception),
        .pc(`CPU_CORE_WRAPPER.trace_iaddr), .insn(`CPU_CORE_WRAPPER.trace_instr),
        .write_valid(first || second || third), .rd(rd), .value(value)
    );
endmodule

bind tb_top precov_e603_trace precov_trace ();
