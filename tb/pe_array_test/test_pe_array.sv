`timescale 1ns/1ps
// Systolic array testbench. Runs the same cases on 3x3, 4x4, and 8x8 arrays and
// checks every bottom-edge result and status flag, including idle slots.
module test_pe_array;
  logic clk = 0;
  `include "tb/report.svh"
  always #5 clk = ~clk;

  pe_array_harness #(.DIM(3)) u_dim3 (.clk(clk));
  pe_array_harness #(.DIM(4)) u_dim4 (.clk(clk));
  pe_array_harness #(.DIM(8)) u_dim8 (.clk(clk));

  initial begin
    report_init();
    u_dim3.run_all();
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
  localparam int TILES = 8;
  // Minimum idle slots between streams. Array row r uses its weights for the
  // last time 2*r + 2*(DIM-1) edges after the last slot of a stream, and first
  // needs the next weights 2*r edges after the next stream starts.
  localparam int LOAD_GAP = 2 * (DIM - 1);

  logic rst = 1, weight_load = 0;
  logic [15:0] a_left [0:DIM-1];
  logic [$clog2(DIM)-1:0] weight_row_idx;
  logic [15:0] weight_row [0:DIM-1];
  logic [31:0] acc_top [0:DIM-1];
  logic [31:0] acc_bottom [0:DIM-1];
  logic [DIM-1:0] overflow_bottom, inexact_bottom;

  pe_array #(.DIM(DIM)) dut (
      .clk(clk), .rst(rst), .weight_load_i(weight_load),
      .weight_row_idx_i(weight_row_idx), .weight_row_i(weight_row),
      .a_left_i(a_left), .acc_top_i(acc_top), .acc_bottom_o(acc_bottom),
      .overflow_bottom_o(overflow_bottom), .inexact_bottom_o(inexact_bottom));

  // Stimulus and expected values, indexed by slot. The tables stay out of the
  // waveform to keep the build and the dump small.
  /* verilator tracing_off */
  logic [15:0] act [0:SLOTS-1][0:DIM-1];
  logic [31:0] top [0:SLOTS-1][0:DIM-1];
  logic [31:0] exp_acc [0:SLOTS-1][0:DIM-1];
  logic exp_overflow [0:SLOTS-1][0:DIM-1];
  logic exp_inexact [0:SLOTS-1][0:DIM-1];
  logic [15:0] tile [0:TILES-1][0:DIM-1][0:DIM-1];

  // Weight loads issued during a run, indexed by clock edge.
  logic load_en [0:SLOTS-1];
  int load_tile_idx [0:SLOTS-1];
  int load_row_idx [0:SLOTS-1];
  /* verilator tracing_on */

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
    for (int n = 0; n < SLOTS; n++) load_en[n] = 0;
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

  // Hold load enable low with random data and row number on the port.
  task automatic idle_load_port();
    weight_load = 0;
    weight_row_idx = $bits(weight_row_idx)'($urandom);
    for (int c = 0; c < DIM; c++) weight_row[c] = random_bf16();
  endtask

  task automatic drive_load(input int t, input int r);
    weight_load = 1;
    weight_row_idx = $bits(weight_row_idx)'(r);
    weight_row = tile[t][r];
  endtask

  // Load a full tile into an idle array, one row per cycle. Then issue a load
  // for each row number above the last row, which must select no row.
  task automatic load_tile(input int t);
    for (int r = 0; r < DIM; r++) begin
      @(negedge clk);
      drive_load(t, r);
    end
    for (int r = DIM; r < 2 ** $bits(weight_row_idx); r++) begin
      @(negedge clk);
      idle_load_port();
      weight_load = 1;
      weight_row_idx = $bits(weight_row_idx)'(r);
    end
    @(negedge clk);
    idle_load_port();
  endtask

  task automatic schedule_load(input int edge_n, input int t, input int r);
    if (edge_n < 0 || edge_n >= SLOTS || load_en[edge_n])
      $fatal(1, "DIM=%0d invalid load schedule at edge %0d", DIM, edge_n);
    load_en[edge_n] = 1; load_tile_idx[edge_n] = t; load_row_idx[edge_n] = r;
  endtask

  // Drive slots 0..count-1 with the scheduled weight loads and check every
  // result. When strict is clear, mismatches are recorded for the caller and
  // leave the report alone.
  task automatic run_slots(input string name, input int count, input logic strict);
    mismatches = 0; bad_slot = -1; bad_col = -1;
    for (int n = 0; n < count + 4 * DIM; n++) begin
      if (n < SLOTS && load_en[n]) drive_load(load_tile_idx[n], load_row_idx[n]);
      else idle_load_port();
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

  // Each prepare task fills the slot, tile, and load tables for one test and
  // sets these controls. run_all then loads tile 0 and drives the slots.
  // The large tasks have one call site each, since the simulator build copies a
  // task into every call site.
  string run_name;
  int run_count;       // slots to drive
  logic run_strict;    // 1: every result must match, 0: exactly one must differ
  int bad_slot_expected, bad_col_expected;

  task automatic prepare(input string name, input int count);
    run_name = name; run_count = count; run_strict = 1;
  endtask

  task automatic set_unit_tile();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = 16'h3f80;
  endtask

  task automatic prepare_integers();
    prepare("integer", 200);
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = int_bf16(random_int(15));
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
  endtask

  task automatic prepare_random();
    prepare("random", SLOTS);
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[0][r][c] = random_bf16();
    for (int k = 0; k < SLOTS; k++) begin
      // Every fourth slot is idle, so status from a neighbor shows up there.
      if (k % 4 != 3) begin
        for (int r = 0; r < DIM; r++) act[k][r] = random_bf16();
        for (int c = 0; c < DIM; c++) top[k][c] = {random_bf16(), 16'($urandom)};
        for (int c = 0; c < DIM; c++) if (top[k][c][30:23] == 0) top[k][c] = '0;
        model_slot(k, 0);
      end
    end
  endtask

  // Raise each status event in one array row for a single slot. The other
  // slots are idle and must report clear flags.
  task automatic prepare_status(input int row);
    prepare($sformatf("status row %0d", row), 18);
    set_unit_tile();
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
  endtask

  // Overflow in consecutive slots, with the overflowing row changing per slot
  // and the set of overflowing columns changing per slot.
  task automatic prepare_adjacent_status();
    prepare("adjacent status", 6 * DIM);
    set_unit_tile();
    for (int k = 0; k < 6 * DIM; k++) begin
      act[k][(k * 5) % DIM] = 16'h7f00;
      for (int c = 0; c < DIM; c++) begin
        automatic logic hit = ((k + c) % 3) != 0;
        top[k][c] = hit ? 32'h7f7fffff : 32'h0;
        exp_acc[k][c] = hit ? 32'h7f800000 : 32'h7f000000;
        exp_overflow[k][c] = hit; exp_inexact[k][c] = hit;
      end
    end
  endtask

  // Integer weight tiles where every weight differs between consecutive tiles.
  task automatic make_integer_tiles();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) begin
      automatic int w = random_int(7);
      for (int t = 0; t < TILES; t++) tile[t][r][c] = int_bf16(w + t);
    end
  endtask

  // Fill slots first..first+length-1 with positive activations for tile t, so
  // a single misplaced weight always changes a result. Fractional top partial
  // sums make most results inexact, so status is active while weights load.
  task automatic make_stream(input int first, input int length, input int t);
    for (int k = first; k < first + length; k++) begin
      for (int r = 0; r < DIM; r++) act[k][r] = int_bf16(1 + int'($urandom_range(14)));
      for (int c = 0; c < DIM; c++)
        top[k][c] = {1'($urandom), 8'(123 + $urandom_range(8)), 23'($urandom)};
      model_slot(k, t);
    end
  endtask

  // Load each row on the last edge that uses the old weights in that row.
  // Row shift_row moves by shift edges.
  task automatic schedule_tile(input int last_slot, input int t, input int shift_row, input int shift);
    for (int r = 0; r < DIM; r++)
      schedule_load(last_slot + 2 * (DIM - 1) + 2 * r + (r == shift_row ? shift : 0), t, r);
  endtask

  // Replace one row after a full tile load. The other rows keep their weights.
  // Tile 2 holds the expected combination.
  task automatic prepare_single_row(input int row);
    prepare($sformatf("single row %0d", row), 4);
    make_integer_tiles();
    tile[2] = tile[0];
    tile[2][row] = tile[1][row];
    make_stream(0, 4, 2);
  endtask

  // Back-to-back streams of several lengths at the minimum gap, down to a
  // single activation row per weight tile.
  task automatic prepare_tight_streams();
    static int lengths [0:TILES-1] = '{8, 1, 1, 2, 3, 1, 7, 4};
    automatic int first = 0;
    make_integer_tiles();
    for (int t = 0; t < TILES; t++) begin
      make_stream(first, lengths[t], t);
      first += lengths[t];
      if (t < TILES - 1) begin
        schedule_tile(first - 1, t + 1, -1, 0);
        first += LOAD_GAP;
      end
    end
    prepare("tight streams", first);
  endtask

  // Streams with random lengths and gaps. Each row loads on a random free edge
  // inside its legal window, so rows load out of order.
  task automatic prepare_random_windows();
    automatic int first = 0;
    make_integer_tiles();
    for (int t = 0; t < TILES; t++) begin
      automatic int last, gap, edge_n;
      automatic int length = 1 + int'($urandom_range(11));
      make_stream(first, length, t);
      last = first + length - 1;
      gap = LOAD_GAP + int'($urandom_range(10));
      first += length;
      if (t < TILES - 1) begin
        first += gap;
        for (int r = 0; r < DIM; r++) begin
          do edge_n = last + 2 * (DIM - 1) + 2 * r + int'($urandom_range(gap - LOAD_GAP));
          while (load_en[edge_n]);
          schedule_load(edge_n, t + 1, r);
        end
      end
    end
    prepare("random windows", first);
  endtask

  // Overflow next to a tile change from 1.0 to 2.0 at the minimum gap. The
  // slots on each side of the change overflow only with the newer tile. Status
  // from slot 1 moves between rows on the same clock edges as the row loads.
  task automatic prepare_tile_overflow(input int row);
    automatic int next = 4 + LOAD_GAP;
    prepare($sformatf("tile overflow row %0d", row), next + 4);
    set_unit_tile();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) tile[1][r][c] = 16'h4000;
    for (int k = 1; k < 4; k++) act[k][row] = 16'h7f00;
    act[next][row] = 16'h7f00; act[next+1][row] = 16'h7e80;
    for (int c = 0; c < DIM; c++) begin
      for (int k = 1; k < 3; k++) begin
        top[k][c] = 32'h7f7fffff; exp_acc[k][c] = 32'h7f800000;
        exp_overflow[k][c] = 1; exp_inexact[k][c] = 1;
      end
      exp_acc[3][c] = 32'h7f000000;
      exp_acc[next][c] = 32'h7f800000;
      exp_overflow[next][c] = 1; exp_inexact[next][c] = 1;
      exp_acc[next+1][c] = 32'h7f000000;
    end
    schedule_tile(3, 1, -1, 0);
  endtask

  // Move one row load, or the next stream, by one edge from the tightest
  // schedule. Each move corrupts exactly one result.
  // Variants 2*r and 2*r+1 load row r early and late. Variant 2*DIM starts the
  // next stream early.
  task automatic prepare_load_timing(input int variant);
    localparam int LEN = 8;
    automatic int next = LEN + LOAD_GAP;
    automatic int shift_row = variant / 2;
    automatic int shift = (variant % 2 == 0) ? -1 : 1;
    if (variant == 2 * DIM) begin
      prepare("early stream", next - 1 + LEN);
      next--; shift_row = -1; shift = 0;
      bad_slot_expected = next; bad_col_expected = 0;
    end else if (shift < 0) begin
      // An early load reaches the last column before its final use.
      prepare($sformatf("early load row %0d", shift_row), next + LEN);
      bad_slot_expected = LEN - 1; bad_col_expected = DIM - 1;
    end else begin
      // A late load misses the first use in column 0.
      prepare($sformatf("late load row %0d", shift_row), next + LEN);
      bad_slot_expected = next; bad_col_expected = 0;
    end
    run_strict = 0;
    make_integer_tiles();
    for (int s = 0; s < 2; s++) make_stream(s * next, LEN, s);
    schedule_tile(LEN - 1, 1, shift_row, shift);
  endtask

  // Slots that must return their top partial sums, since reset clears weights.
  task automatic prepare_reset(input int variant);
    prepare($sformatf("after reset %0d", variant), 4);
    set_unit_tile();
    for (int k = 0; k < 4; k++) for (int i = 0; i < DIM; i++) begin
      act[k][i] = int_bf16(3);
      top[k][i] = real_fp32(real'(k + i + 1)); exp_acc[k][i] = top[k][i];
    end
  endtask

  // Fill the array with one activation value, reset it while a weight load is
  // requested, then check that the array stays clear while the earlier
  // wavefront would drain. Overflowing activations expose status that survives
  // reset. Infinite activations expose surviving activations, since
  // infinity * 0 gives NaN.
  task automatic fill_and_reset(input int variant);
    automatic logic [15:0] fill = (variant == 0) ? 16'h7f00 : 16'h7f80;
    for (int i = 0; i < DIM; i++) begin a_left[i] = fill; acc_top[i] = 32'h7f7fffff; end
    repeat (4 * DIM) @(negedge clk);
    if (overflow_bottom !== {DIM{variant == 0}} || acc_bottom[DIM-1] !== 32'h7f800000)
      test_pe_array.report_failure($sformatf("DIM=%0d reset setup fill=%h got=%h ovf=%b",
          DIM, fill, acc_bottom[DIM-1], overflow_bottom));
    test_pe_array.report_case_done();
    rst = 1; drive_load(0, DIM - 1);
    @(negedge clk);
    rst = 0; idle_load_port();
    for (int i = 0; i < DIM; i++) begin a_left[i] = '0; acc_top[i] = '0; end
    for (int n = 0; n < 4 * DIM; n++) begin
      for (int c = 0; c < DIM; c++)
        if (acc_bottom[c] !== '0 || overflow_bottom[c] !== 0 || inexact_bottom[c] !== 0)
          test_pe_array.report_failure($sformatf("DIM=%0d reset drain cycle=%0d col=%0d got=%h ovf=%b inx=%b",
              DIM, n, c, acc_bottom[c], overflow_bottom[c], inexact_bottom[c]));
      test_pe_array.report_case_done();
      @(negedge clk);
    end
  endtask

  // Test numbers, in run order.
  localparam int RANDOM_FIRST = 1;
  localparam int STATUS_FIRST = RANDOM_FIRST + 4;
  localparam int ADJACENT = STATUS_FIRST + DIM;
  localparam int SINGLE_FIRST = ADJACENT + 1;
  localparam int TIGHT = SINGLE_FIRST + DIM;
  localparam int WINDOWS_FIRST = TIGHT + 1;
  localparam int TILE_OVF_FIRST = WINDOWS_FIRST + 4;
  localparam int TIMING_FIRST = TILE_OVF_FIRST + DIM;
  localparam int RESET_FIRST = TIMING_FIRST + 2 * DIM + 1;
  localparam int TESTS = RESET_FIRST + 2;

  task automatic run_all();
    for (int i = 0; i < DIM; i++) begin a_left[i] = '0; acc_top[i] = '0; end
    idle_load_port();
    repeat (3) @(negedge clk);
    rst = 0;
    /* verilator unroll_disable */
    for (int id = 0; id < TESTS; id++) begin
      clear_slots();
      if (id < RANDOM_FIRST) prepare_integers();
      else if (id < STATUS_FIRST) prepare_random();
      else if (id < ADJACENT) prepare_status(id - STATUS_FIRST);
      else if (id < SINGLE_FIRST) prepare_adjacent_status();
      else if (id < TIGHT) prepare_single_row(id - SINGLE_FIRST);
      else if (id < WINDOWS_FIRST) prepare_tight_streams();
      else if (id < TILE_OVF_FIRST) prepare_random_windows();
      else if (id < TIMING_FIRST) prepare_tile_overflow(id - TILE_OVF_FIRST);
      else if (id < RESET_FIRST) prepare_load_timing(id - TIMING_FIRST);
      else prepare_reset(id - RESET_FIRST);

      load_tile(0);
      if (id >= SINGLE_FIRST && id < TIGHT) begin
        drive_load(1, id - SINGLE_FIRST);
        @(negedge clk);
        idle_load_port();
      end
      if (id >= RESET_FIRST) fill_and_reset(id - RESET_FIRST);

      run_slots(run_name, run_count, run_strict);
      if (!run_strict) begin
        if (mismatches != 1 || bad_slot != bad_slot_expected || bad_col != bad_col_expected)
          test_pe_array.report_failure($sformatf(
              "DIM=%0d %s expected one mismatch at slot=%0d col=%0d, got %0d, last at slot=%0d col=%0d",
              DIM, run_name, bad_slot_expected, bad_col_expected, mismatches, bad_slot, bad_col));
        test_pe_array.report_case_done();
      end
    end
  endtask
endmodule
