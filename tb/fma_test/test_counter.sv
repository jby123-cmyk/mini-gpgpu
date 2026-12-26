// SystemVerilog testbench for counter
`timescale 1ns/1ps

module test_counter;
  `include "tb/report.svh"

  logic       clk;
  logic       rst;
  logic [5:0] count;

  counter dut (
      .clk  (clk),
      .rst  (rst),
      .count(count)
  );

  initial clk = 1'b0;
  always #5 clk = ~clk;

  task automatic check_eq(string name, logic [5:0] got, logic [5:0] exp);
    current_case_failed = 0;
    if (got !== exp)
      report_failure($sformatf("%s: got %0d want %0d", name, got, exp));
    report_case_done();
  endtask

  initial begin
    report_init();
    rst = 1'b1;
    repeat (2) @(posedge clk);
    rst = 1'b0;
    @(posedge clk);

    begin
      automatic logic [5:0] start = count;
      repeat (5) @(posedge clk);
      check_eq("count after 5 cycles", count, start + 6'd5);
    end

    report_finish();
  end

  initial begin
    $dumpfile("dump.fst");
    $dumpvars(0, test_counter);
  end
endmodule
