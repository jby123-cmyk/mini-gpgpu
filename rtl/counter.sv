module counter(input logic clk, input logic rst, output logic [5:0] count);
    always_ff @(posedge clk) begin
        if (rst) count <= 6'd0;
        else count <= count + 6'd1;
    end
endmodule
