bind Rocket precov_monitor precov_trace (
    .clock(clock), .reset(reset), .valid(coreMonitorBundle_valid),
    .pc(coreMonitorBundle_pc), .insn(coreMonitorBundle_inst),
    .write_valid(coreMonitorBundle_wrenx), .rd(coreMonitorBundle_wrdst),
    .value(coreMonitorBundle_wrdata)
);
