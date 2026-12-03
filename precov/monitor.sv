module precov_monitor (
    input logic clock, reset, valid,
    input logic [63:0] pc,
    input logic [31:0] insn,
    input logic write_valid,
    input logic [4:0] rd,
    input logic [63:0] value
);
    always @(posedge clock) begin
        if (!reset && valid)
            $display("PRECOV_RETIRE %016h %08h %02h %016h", pc, insn,
                     write_valid === 1'b1 ? rd : 5'b0, value);
    end
endmodule
