`define PRECOV_C910_CORE tb.x_soc.x_cpu_sub_system_axi.x_rv_integration_platform.x_cpu_top.x_ct_top_0.x_ct_core
`define PRECOV_C910_RTU `PRECOV_C910_CORE.x_ct_rtu_top
`define PRECOV_C910_IU `PRECOV_C910_CORE.x_ct_iu_top.x_ct_iu_rbus

module precov_c910_adapter;
    typedef struct packed {
        logic [63:0] pc;
        logic [31:0] insn;
        logic [4:0] rd;
        logic [63:0] value;
    } retirement_t;

    wire clock = `PRECOV_C910_RTU.forever_cpuclk;
    wire reset = !`PRECOV_C910_RTU.cpurst_b;
    logic [6:0] physical[128];
    logic [4:0] destination[128];
    bit dispatched[128];
    logic [63:0] written_value[128];
    bit written[128];
    retirement_t events[$], current;
    logic valid = 0;

    task automatic dispatch(input logic enabled, input logic [6:0] iid,
                            input logic [6:0] preg, input logic [4:0] rd);
        if (enabled) begin
            dispatched[iid] = 1;
            physical[iid] = preg;
            destination[iid] = rd;
            written[preg] = 0;
        end
    endtask

    task automatic capture_write(input logic enabled, input logic [6:0] preg,
                                 input logic [63:0] value);
        if (enabled) begin
            written[preg] = 1;
            written_value[preg] = value;
        end
    endtask

    task automatic retire(input logic enabled, input logic [39:0] pc,
                          input logic [6:0] iid);
        retirement_t entry;
        logic [31:0] pat_word;
        logic [6:0] preg;

        if (enabled && pc < 40'h40000 && pc[1:0] == 2'b0) begin
            pat_word = tb.mem_inst_temp[pc[17:2]];
            entry.pc = {24'b0, pc};
            entry.insn = {pat_word[7:0], pat_word[15:8], pat_word[23:16], pat_word[31:24]};
            preg = physical[iid];
            entry.rd = 0;
            entry.value = 0;
            if (dispatched[iid] && written[preg]) begin
                entry.rd = destination[iid];
                entry.value = written_value[preg];
            end
            events.push_back(entry);
        end
        if (enabled)
            dispatched[iid] = 0;
    endtask

    always @(posedge clock) begin
        if (reset) begin
            foreach (dispatched[entry]) dispatched[entry] = 0;
            foreach (written[entry]) written[entry] = 0;
            events.delete();
        end else begin
            capture_write(`PRECOV_C910_IU.rbus_pipe0_wb_vld[0],
                          `PRECOV_C910_IU.rbus_pipe0_wb_preg_dup0,
                          `PRECOV_C910_IU.rbus_pipe0_wb_data);
            capture_write(`PRECOV_C910_IU.rbus_pipe1_wb_vld[0],
                          `PRECOV_C910_IU.rbus_pipe1_wb_preg_dup0,
                          `PRECOV_C910_IU.rbus_pipe1_wb_data);

            retire(`PRECOV_C910_RTU.rtu_pad_retire0, `PRECOV_C910_RTU.rtu_pad_retire0_pc,
                   `PRECOV_C910_RTU.rob_pst_retire_inst0_iid);
            retire(`PRECOV_C910_RTU.rtu_pad_retire1, `PRECOV_C910_RTU.rtu_pad_retire1_pc,
                   `PRECOV_C910_RTU.rob_pst_retire_inst1_iid);
            retire(`PRECOV_C910_RTU.rtu_pad_retire2, `PRECOV_C910_RTU.rtu_pad_retire2_pc,
                   `PRECOV_C910_RTU.rob_pst_retire_inst2_iid);

            if (`PRECOV_C910_RTU.rtu_yy_xx_flush) begin
                foreach (dispatched[entry]) dispatched[entry] = 0;
            end else begin
                dispatch(`PRECOV_C910_RTU.idu_rtu_pst_dis_inst0_preg_vld,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst0_preg_iid,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst0_preg,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst0_dst_reg);
                dispatch(`PRECOV_C910_RTU.idu_rtu_pst_dis_inst1_preg_vld,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst1_preg_iid,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst1_preg,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst1_dst_reg);
                dispatch(`PRECOV_C910_RTU.idu_rtu_pst_dis_inst2_preg_vld,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst2_preg_iid,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst2_preg,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst2_dst_reg);
                dispatch(`PRECOV_C910_RTU.idu_rtu_pst_dis_inst3_preg_vld,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst3_preg_iid,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst3_preg,
                         `PRECOV_C910_RTU.idu_rtu_pst_dis_inst3_dst_reg);
            end
        end
    end

    always @(negedge clock) begin
        valid = events.size() != 0;
        if (valid)
            current = events.pop_front();
    end

    precov_monitor monitor (.clock(clock), .reset(reset), .valid(valid), .pc(current.pc),
                            .insn(current.insn), .write_valid(1'b1), .rd(current.rd),
                            .value(current.value));
endmodule

bind tb precov_c910_adapter precov_trace ();

`undef PRECOV_C910_CORE
`undef PRECOV_C910_RTU
`undef PRECOV_C910_IU
