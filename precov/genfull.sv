bind VexRiscv precov_monitor precov_trace (
    .clock(clk), .reset(reset), .valid(lastStageIsFiring),
    .pc({32'b0, lastStagePc}), .insn(lastStageInstruction),
    .write_valid(lastStageRegFileWrite_valid), .rd(lastStageRegFileWrite_payload_address),
    .value({32'b0, lastStageRegFileWrite_payload_data})
);
