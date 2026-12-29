`timescale 1ns/1ps
// Systolic array testbench. Runs the same cases on a 4x4 and an 8x8 array and
// checks every bottom-edge result and status flag, including idle slots.
module test_pe_array;
  logic clk = 0;
  `include "tb/report.svh"
  always #5 clk = ~clk;

  pe_array_harness #(.DIM(4)) u_dim4 (.clk(clk));
  pe_array_harness #(.DIM(8)) u_dim8 (.clk(clk));

  initial begin
    report_init();
    u_dim4.run_all();
    u_dim8.run_all();
    report_finish();
  end

  initial begin
    $dumpfile("dump.fst");
    $dumpvars(0, test_pe_array);
  end
endmodule

// Drives one array from a table of slots. Slot k enters array row 0, column 0
// on clock edge k of a run. Row r and column c are staggered by 2*r and 2*c.
module pe_array_harness #(
    parameter int DIM = 4
) (
    input logic clk
);
  `include "tb/fma_test/fp_ref.svh"

  localparam int SLOTS = 512;
  // Idle slots between streams that keep the last activation row on its own
  // weight tile while a whole-tile load takes effect.
  localparam int LOAD_GAP = 4 * (DIM - 1);

  logic rst = 1, weight_load = 0;
  logic [15:0] a_left [0:DIM-1];
  logic [15:0] weight [0:DIM-1][0:DIM-1];
  logic [31:0] acc_top [0:DIM-1];
  logic [31:0] acc_bottom [0:DIM-1];
  logic [DIM-1:0] overflow_bottom, inexact_bottom;

  pe_array #(.DIM(DIM)) dut (
      .clk(clk), .rst(rst), .weight_load_i(weight_load), .a_left_i(a_left),
      .weight_i(weight), .acc_top_i(acc_top), .acc_bottom_o(acc_bottom),
      .overflow_bottom_o(overflow_bottom), .inexact_bottom_o(inexact_bottom));

  // Stimulus and expected values, indexed by slot.
  logic [15:0] act [0:SLOTS-1][0:DIM-1];
  logic [31:0] top [0:SLOTS-1][0:DIM-1];
  logic [31:0] exp_acc [0:SLOTS-1][0:DIM-1];
  logic exp_overflow [0:SLOTS-1][0:DIM-1];
  logic exp_inexact [0:SLOTS-1][0:DIM-1];
  logic [15:0] tile [0:1][0:DIM-1][0:DIM-1];

  // Mismatch record from the latest run.
  int mismatches, bad_slot, bad_col;

  function automatic int random_int(input int limit);
    return int'($urandom_range(2 * limit)) - limit;
  endfunction

  function automatic logic [15:0] int_bf16(input int value);
    logic [31:0] bits = real_fp32(real'(value));
    return bits[31:16];
  endfunction

  // Random BF16 with an unbiased exponent in [-4, 4], or occasionally zero.
  function automatic logic [15:0] random_bf16();
    if ($urandom_range(15) == 0) return 16'h0000;
    return {1'($urandom), 8'(123 + $urandom_range(8)), 7'($urandom)};
  endfunction

  function automatic real bf16_value(input logic [15:0] x);
    return fp32_value({x, 16'b0});
  endfunction

  task automatic clear_slots();
    for (int k = 0; k < SLOTS; k++) for (int i = 0; i < DIM; i++) begin
      act[k][i] = '0; top[k][i] = '0; exp_acc[k][i] = '0;
      exp_overflow[k][i] = 0; exp_inexact[k][i] = 0;
    end
  endtask

  // Expected result for a slot whose sums stay finite. The operand exponents
  // used here keep each FP32-plus-product sum exact in a 64-bit real, so
  // real_fp32 performs the only rounding.
  task automatic model_slot(input int k, input int t);
    for (int c = 0; c < DIM; c++) begin
      automatic logic [31:0] acc = top[k][c];
      automatic logic rounded = 0;
      for (int r = 0; r < DIM; r++) begin
        automatic real exact = fp32_value(acc) + bf16_value(act[k][r]) * bf16_value(tile[t][r][c]);
        acc = real_fp32(exact);
        if (fp32_value(acc) != exact) rounded = 1;
      end
      exp_acc[k][c] = acc;
      exp_inexact[k][c] = rounded;
      exp_overflow[k][c] = 0;
    end
  endtask

  task automatic load_tile(input int t);
    @(negedge clk);
    weight = tile[t];
    weight_load = 1;
    @(negedge clk);
    weight_load = 0;
  endtask

  // Drive slots 0..count-1 and check every result. Tile 1 loads on clock edge
  // load_at, and a negative load_at keeps the current tile. When strict is
  // clear, mismatches are recorded for the caller and leave the report alone.
  task automatic run_slots(input string name, input int count, input int load_at, input logic strict);
    mismatches = 0; bad_slot = -1; bad_col = -1;
    for (int n = 0; n < count + 4 * DIM; n++) begin
      weight_load = (n == load_at);
      if (n == load_at) weight = tile[1];
      for (int i = 0; i < DIM; i++) begin
        automatic int k = n - 2 * i;
        a_left[i] = (k >= 0 && k < count) ? act[k][i] : '0;
        acc_top[i] = (k >= 0 && k < count) ? top[k][i] : '0;
      end
      // Column c of slot k is registered at the bottom edge after clock edge
      // k + 2*(DIM-1) + 2*c + 1, so it is visible ahead of the edge after that.
      for (int c = 0; c < DIM; c++) begin
        automatic int k = n - 2 * DIM - 2 * c;
        if (k >= 0 && k < count) begin
          if (acc_bottom[c] !== exp_acc[k][c] || overflow_bottom[c] !== exp_overflow[k][c] ||
              inexact_bottom[c] !== exp_inexact[k][c]) begin
            mismatches++; bad_slot = k; bad_col = c;
            if (strict) test_pe_array.report_failure($sformatf(
                "DIM=%0d %s slot=%0d col=%0d got=%h ovf=%b inx=%b expected=%h ovf=%b inx=%b",
                DIM, name, k, c, acc_bottom[c], overflow_bottom[c], inexact_bottom[c],
                exp_acc[k][c], exp_overflow[k][c], exp_inexact[k][c]));
          end
          if (strict) test_pe_array.report_case_done();
        end
      end
      @(negedge clk);
    end
  endtask

  task automatic test_integers();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = int_bf16(random_int(15));
    clear_slots();
    for (int k = 0; k < 200; k++) begin
      automatic int a_int [0:DIM-1];
      for (int r = 0; r < DIM; r++) begin a_int[r] = random_int(15); act[k][r] = int_bf16(a_int[r]); end
      for (int c = 0; c < DIM; c++) begin
        automatic int sum = random_int(1000);
        top[k][c] = real_fp32(real'(sum));
        for (int r = 0; r < DIM; r++) sum += a_int[r] * $rtoi(bf16_value(tile[0][r][c]));
        exp_acc[k][c] = real_fp32(real'(sum));
      end
    end
    load_tile(0);
    run_slots("integer", 200, -1, 1);
  endtask

  task automatic test_random();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = random_bf16();
    clear_slots();
    for (int k = 0; k < SLOTS; k++) begin
      // Every fourth slot is idle, so status from a neighbor shows up there.
      if (k % 4 != 3) begin
        for (int r = 0; r < DIM; r++) act[k][r] = random_bf16();
        for (int c = 0; c < DIM; c++) top[k][c] = {random_bf16(), 16'($urandom)};
        for (int c = 0; c < DIM; c++) if (top[k][c][30:23] == 0) top[k][c] = '0;
        model_slot(k, 0);
      end
    end
    load_tile(0);
    run_slots("random", SLOTS, -1, 1);
  endtask

  // Raise each status event in one array row for a single slot. The other
  // slots are idle and must report clear flags.
  task automatic test_status();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = 16'h3f80;
    load_tile(0);
    for (int row = 0; row < DIM; row++) begin
      clear_slots();
      for (int c = 0; c < DIM; c++) begin
        // Slot 2: 2^127 plus the largest finite FP32 overflows.
        top[2][c] = 32'h7f7fffff; exp_acc[2][c] = 32'h7f800000;
        exp_overflow[2][c] = 1; exp_inexact[2][c] = 1;
        // Slot 6: 1 + 2^-30 rounds to 1.
        top[6][c] = 32'h3f800000; exp_acc[6][c] = 32'h3f800000; exp_inexact[6][c] = 1;
        // Slot 10: an infinite activation passes through with clear flags.
        top[10][c] = 32'h3f800000; exp_acc[10][c] = 32'h7f800000;
        // Slot 14: overflow, then -infinity in the next row, gives NaN and
        // keeps the overflow status.
        if (row < DIM - 1) begin
          top[14][c] = 32'h7f7fffff; exp_acc[14][c] = 32'h7fc00000;
          exp_overflow[14][c] = 1; exp_inexact[14][c] = 1;
        end
      end
      act[2][row] = 16'h7f00;
      act[6][row] = 16'h3080;
      act[10][row] = 16'h7f80;
      if (row < DIM - 1) begin act[14][row] = 16'h7f00; act[14][row+1] = 16'hff80; end
      run_slots($sformatf("status row %0d", row), 18, -1, 1);
    end
  endtask

  // Overflow in consecutive slots, with the overflowing row changing per slot
  // and the set of overflowing columns changing per slot.
  task automatic test_adjacent_status();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = 16'h3f80;
    clear_slots();
    for (int k = 0; k < 6 * DIM; k++) begin
      act[k][(k * 3) % DIM] = 16'h7f00;
      for (int c = 0; c < DIM; c++) begin
        automatic logic hit = ((k + c) % 3) != 0;
        top[k][c] = hit ? 32'h7f7fffff : 32'h0;
        exp_acc[k][c] = hit ? 32'h7f800000 : 32'h7f000000;
        exp_overflow[k][c] = hit; exp_inexact[k][c] = hit;
      end
    end
    load_tile(0);
    run_slots("adjacent status", 6 * DIM, -1, 1);
  endtask

  // Two streams with different weight tiles. Every activation is nonzero and
  // every weight changes, so a single misplaced weight changes a result.
  task automatic setup_two_streams(input int length, input int gap);
    clear_slots();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) begin
      automatic int w = random_int(7);
      tile[0][r][c] = int_bf16(w); tile[1][r][c] = int_bf16(w + 1);
    end
    for (int s = 0; s < 2; s++) for (int i = 0; i < length; i++) begin
      automatic int k = s * (length + gap) + i;
      for (int r = 0; r < DIM; r++) act[k][r] = int_bf16(1 + int'($urandom_range(14)));
      model_slot(k, s);
    end
    load_tile(0);
  endtask

  task automatic expect_one_bad(input string name, input int slot, input int col);
    if (mismatches != 1 || bad_slot != slot || bad_col != col)
      test_pe_array.report_failure($sformatf(
          "DIM=%0d %s expected one mismatch at slot=%0d col=%0d, got %0d, last at slot=%0d col=%0d",
          DIM, name, slot, col, mismatches, bad_slot, bad_col));
    test_pe_array.report_case_done();
  endtask

  task automatic test_load_timing();
    localparam int LEN = 8;
    // The load edge coincides with the last use of tile 0, and the next stream
    // starts one edge later.
    setup_two_streams(LEN, LOAD_GAP);
    run_slots("tightest load", 2 * LEN + LOAD_GAP, LEN - 1 + LOAD_GAP, 1);
    // One edge early, the load reaches the last cell before its final use.
    setup_two_streams(LEN, LOAD_GAP);
    run_slots("early load", 2 * LEN + LOAD_GAP, LEN - 2 + LOAD_GAP, 0);
    expect_one_bad("early load", LEN - 1, DIM - 1);
    // One edge early, the next stream meets tile 0 in the first cell.
    setup_two_streams(LEN, LOAD_GAP - 1);
    run_slots("early stream", 2 * LEN + LOAD_GAP - 1, LEN - 1 + LOAD_GAP, 0);
    expect_one_bad("early stream", LEN + LOAD_GAP - 1, 0);
  endtask

  // Fill the array with one activation value, reset it while a weight load is
  // requested, then check that the array stays clear and the weights are zero.
  // Overflowing activations expose status that survives reset. Infinite
  // activations expose surviving activations, since infinity * 0 gives NaN.
  task automatic test_reset(input logic [15:0] fill, input logic fill_overflows);
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = 16'h3f80;
    load_tile(0);
    for (int i = 0; i < DIM; i++) begin a_left[i] = fill; acc_top[i] = 32'h7f7fffff; end
    repeat (4 * DIM) @(negedge clk);
    if (overflow_bottom !== {DIM{fill_overflows}} || acc_bottom[DIM-1] !== 32'h7f800000)
      test_pe_array.report_failure($sformatf("DIM=%0d reset setup fill=%h got=%h ovf=%b", DIM, fill, acc_bottom[DIM-1], overflow_bottom));
    test_pe_array.report_case_done();
    rst = 1; weight_load = 1;
    @(negedge clk);
    rst = 0; weight_load = 0;
    clear_slots();
    for (int k = 8 * DIM; k < 8 * DIM + 4; k++) for (int i = 0; i < DIM; i++) begin
      act[k][i] = int_bf16(3);
      top[k][i] = real_fp32(real'(k + i)); exp_acc[k][i] = top[k][i];
    end
    for (int i = 0; i < DIM; i++) begin a_left[i] = '0; acc_top[i] = '0; end
    // Check the edge directly while the pre-reset wavefront would drain.
    for (int n = 0; n < 4 * DIM; n++) begin
      for (int c = 0; c < DIM; c++)
        if (acc_bottom[c] !== '0 || overflow_bottom[c] !== 0 || inexact_bottom[c] !== 0)
          test_pe_array.report_failure($sformatf("DIM=%0d reset drain cycle=%0d col=%0d got=%h ovf=%b inx=%b",
              DIM, n, c, acc_bottom[c], overflow_bottom[c], inexact_bottom[c]));
      test_pe_array.report_case_done();
      @(negedge clk);
    end
    run_slots("zero weights after reset", 8 * DIM + 4, -1, 1);
  endtask

  task automatic run_all();
    for (int i = 0; i < DIM; i++) begin a_left[i] = '0; acc_top[i] = '0; end
    repeat (3) @(negedge clk);
    rst = 0;
    test_integers();
    repeat (4) test_random();
    test_status();
    test_load_timing();
    test_adjacent_status();
    test_reset(16'h7f00, 1);
    test_reset(16'h7f80, 0);
  endtask
endmodule
