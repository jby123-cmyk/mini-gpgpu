`timescale 1ns/1ps
// Standby tile testbench. Runs the same weight tiles and activation rows
// through an array with direct weight loading and an array with a standby tile,
// checks both against a reference and against each other, and reports the
// fewest cycles per weight tile that give correct results.
module test_pe_array_standby;
  logic clk = 0;
  `include "tb/report.svh"
  always #5 clk = ~clk;

  standby_harness #(.DIM(1)) u_dim1 (.clk(clk));
  standby_harness #(.DIM(2)) u_dim2 (.clk(clk));
  standby_harness #(.DIM(3)) u_dim3 (.clk(clk));
  standby_harness #(.DIM(4)) u_dim4 (.clk(clk));
  standby_harness #(.DIM(5)) u_dim5 (.clk(clk));
  standby_harness #(.DIM(8)) u_dim8 (.clk(clk));

  // Print one line on the console and in the report.
  task automatic report_line(input string message);
    $display("%s", message);
    $fdisplay(report_fd, "%s", message);
  endtask

  initial begin
    report_init();
    report_line("Cycles per weight tile at the tightest correct schedule (predicted)");
    report_line(" DIM    M        direct       standby");
    u_dim1.run_all();
    u_dim2.run_all();
    u_dim3.run_all();
    u_dim4.run_all();
    u_dim5.run_all();
    u_dim8.run_all();
    report_finish();
  end

  initial begin
    $dumpfile("dump.fst");
    $dumpvars(0, test_pe_array_standby);
  end
endmodule

// Drives both arrays from shared data tables and one schedule per array.
// Slot k enters array row 0, column 0 on clock edge k of a run. Row r and
// column c are staggered by 2*r and 2*c. Array 0 loads weights directly, and
// array 1 has a standby tile.
module standby_harness #(
    parameter int DIM = 4
) (
    input logic clk
);
  `include "tb/fma_test/fp_ref.svh"
  `include "tb/pe_array_test/array_ref.svh"

  localparam int DIRECT = 0;
  localparam int STANDBY = 1;
  localparam int IDX_W = (DIM > 1) ? $clog2(DIM) : 1;
  localparam int TILES = 8;
  localparam int ROWS = 1024;
  localparam int SLOTS = 1280;
  // First slot of the first stream. Tile 0 loads ahead of it.
  localparam int LEAD = 2 * DIM + 2;
  // Edges between the first and last column that use a weight row.
  localparam int SPAN = 2 * (DIM - 1);

  logic rst = 1;
  logic weight_load [0:1];
  logic weight_swap [0:1];
  logic [IDX_W-1:0] weight_row_idx [0:1];
  logic [15:0] weight_row [0:1][0:DIM-1];
  logic [15:0] a_left [0:1][0:DIM-1];
  logic [31:0] acc_top [0:1][0:DIM-1];
  logic [31:0] acc_bottom [0:1][0:DIM-1];
  logic [DIM-1:0] overflow_bottom [0:1];
  logic [DIM-1:0] inexact_bottom [0:1];

  for (genvar v = 0; v < 2; v++) begin : gen_array
    pe_array #(.DIM(DIM), .StandbyTile(v == STANDBY)) dut (
        .clk(clk), .rst(rst), .weight_load_i(weight_load[v]),
        .weight_row_idx_i(weight_row_idx[v]), .weight_row_i(weight_row[v]),
        .weight_swap_i(weight_swap[v]), .a_left_i(a_left[v]), .acc_top_i(acc_top[v]),
        .acc_bottom_o(acc_bottom[v]), .overflow_bottom_o(overflow_bottom[v]),
        .inexact_bottom_o(inexact_bottom[v]));
  end

  // The tables stay out of the waveform to keep the build and the dump small.
  /* verilator tracing_off */
  // Shared data, indexed by activation row. exp and got pack
  // {overflow, inexact, partial sum}.
  logic [15:0] tile [0:TILES-1][0:DIM-1][0:DIM-1];
  logic [15:0] act [0:ROWS-1][0:DIM-1];
  logic [31:0] top [0:ROWS-1][0:DIM-1];
  logic [33:0] exp [0:ROWS-1][0:DIM-1];
  logic [33:0] got [0:1][0:ROWS-1][0:DIM-1];

  // Schedules, indexed by array and slot. slot_row is -1 in an idle slot.
  int slot_row [0:1][0:SLOTS-1];
  logic load_en [0:1][0:SLOTS-1];
  int load_tile [0:1][0:SLOTS-1];
  int load_row [0:1][0:SLOTS-1];
  logic swap_en [0:1][0:SLOTS-1];
  /* verilator tracing_on */

  // Streams of the current test. Tile t applies to stream_len[t] activation
  // rows starting at stream_first[t].
  int streams;
  int stream_len [0:TILES-1];
  int stream_first [0:TILES-1];
  // Correct results seen in each stream, and the clock edge of the latest one.
  int stream_correct [0:1][0:TILES-1];
  int stream_done [0:1][0:TILES-1];

  string run_name;
  int run_count;       // slots to drive
  int run_rows;        // activation rows in the run
  int cut [0:1];       // edges by which the last stream starts too early
  int reset_edge;      // edge with reset asserted, or -1
  logic run_modeled;   // 1: exp is valid, 0: compare the two arrays only
  // Idle slots at or after this one must return zero. Infinite weights turn
  // idle slots into NaN, so raw data moves it past the affected slots.
  int idle_first;

  // Results that must differ from the reference, as inclusive ranges of
  // activation rows and columns. The range is empty when bad_first > bad_last.
  int bad_first [0:1];
  int bad_last [0:1];
  int bad_col_lo [0:1];
  int bad_col_hi [0:1];

  task automatic clear_run(input string name);
    // Raw weights from the previous run stay in use until the first stream.
    idle_first = run_modeled ? 0 : LEAD;
    run_name = name; run_count = 0; run_rows = 0; reset_edge = -1;
    run_modeled = 1; streams = 0;
    for (int v = 0; v < 2; v++) begin
      for (int t = 0; t < TILES; t++) begin stream_correct[v][t] = 0; stream_done[v][t] = 0; end
      bad_first[v] = 0; bad_last[v] = -1; bad_col_lo[v] = 0; bad_col_hi[v] = DIM - 1;
      cut[v] = 0;
      for (int k = 0; k < SLOTS; k++) begin
        slot_row[v][k] = -1; load_en[v][k] = 0; swap_en[v][k] = 0;
      end
    end
  endtask

  // The simulator build copies a task into every call site and unrolls short
  // loops. The larger tasks have one call site each, and the loops around them
  // stay rolled to keep the build short.

  // ---------------------------------------------------------------- Data

  task automatic add_stream(input int length);
    stream_first[streams] = run_rows; stream_len[streams] = length;
    streams++; run_rows += length;
    if (run_rows > ROWS) $fatal(1, "DIM=%0d %s has too many activation rows", DIM, run_name);
  endtask

  // Small integers with exact integer sums. Every weight differs between
  // consecutive tiles and every activation is positive, so one stale weight
  // changes a result.
  task automatic fill_integers();
    for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++) begin
      automatic int w = random_int(7);
      for (int t = 0; t < TILES; t++) tile[t][r][c] = int_bf16(w + t);
    end
    for (int t = 0; t < streams; t++)
      for (int k = stream_first[t]; k < stream_first[t] + stream_len[t]; k++) begin
        automatic int a_int [0:DIM-1];
        for (int r = 0; r < DIM; r++) begin
          a_int[r] = 1 + int'($urandom_range(14)); act[k][r] = int_bf16(a_int[r]);
        end
        for (int c = 0; c < DIM; c++) begin
          automatic int sum = random_int(1000);
          top[k][c] = real_fp32(real'(sum));
          for (int r = 0; r < DIM; r++) sum += a_int[r] * $rtoi(bf16_value(tile[t][r][c]));
          exp[k][c] = {2'b00, real_fp32(real'(sum))};
        end
      end
  endtask

  // Random BF16 values. Their exponents keep each sum exact in a 64-bit real,
  // so real_fp32 performs the only rounding.
  task automatic fill_random();
    for (int t = 0; t < TILES; t++) for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++)
      tile[t][r][c] = random_bf16();
    for (int t = 0; t < streams; t++)
      for (int k = stream_first[t]; k < stream_first[t] + stream_len[t]; k++) begin
        for (int r = 0; r < DIM; r++) act[k][r] = random_bf16();
        for (int c = 0; c < DIM; c++) begin
          automatic logic [31:0] acc = {1'($urandom), 8'(123 + $urandom_range(8)), 23'($urandom)};
          automatic logic rounded = 0;
          top[k][c] = acc;
          for (int r = 0; r < DIM; r++) begin
            automatic real exact = fp32_value(acc) + bf16_value(act[k][r]) * bf16_value(tile[t][r][c]);
            acc = real_fp32(exact);
            if (fp32_value(acc) != exact) rounded = 1;
          end
          exp[k][c] = {1'b0, rounded, acc};
        end
      end
  endtask

  // Any bit pattern, including infinities, NaNs, and subnormals, with large
  // magnitudes favored so sums overflow. The two arrays check each other.
  task automatic fill_raw();
    run_modeled = 0; idle_first = SLOTS;
    for (int t = 0; t < TILES; t++) for (int r = 0; r < DIM; r++) for (int c = 0; c < DIM; c++)
      tile[t][r][c] = ($urandom_range(7) == 0) ? 16'($urandom) : {1'($urandom), 8'(188 + $urandom_range(3)), 7'($urandom)};
    for (int k = 0; k < run_rows; k++) begin
      for (int r = 0; r < DIM; r++)
        act[k][r] = ($urandom_range(31) == 0) ? 16'($urandom) : {1'($urandom), 8'(188 + $urandom_range(3)), 7'($urandom)};
      for (int c = 0; c < DIM; c++) top[k][c] = $urandom;
    end
  endtask

  // Expect every activation row to return its top partial sum.
  task automatic expect_zero_weights();
    for (int k = 0; k < run_rows; k++) for (int c = 0; c < DIM; c++) exp[k][c] = {2'b00, top[k][c]};
  endtask

  // ------------------------------------------------------------ Schedules

  task automatic schedule_load(input int v, input int edge_n, input int t, input int r);
    if (edge_n < 0 || edge_n >= SLOTS || load_en[v][edge_n])
      $fatal(1, "DIM=%0d %s array %0d invalid load at edge %0d", DIM, run_name, v, edge_n);
    load_en[v][edge_n] = 1; load_tile[v][edge_n] = t; load_row[v][edge_n] = r;
  endtask

  task automatic place_stream(input int v, input int t, input int start);
    if (start + stream_len[t] > SLOTS) $fatal(1, "DIM=%0d %s exceeds the slot table", DIM, run_name);
    for (int k = 0; k < stream_len[t]; k++) slot_row[v][start+k] = stream_first[t] + k;
    if (start + stream_len[t] > run_count) run_count = start + stream_len[t];
  endtask

  // Lay out every stream for one array. With slack 0, streams start as early as
  // the load window allows and rows load on their first legal edge. A larger
  // slack adds random idle slots and loads each row on a random free edge in
  // its window. The last stream starts cut[v] edges ahead of the earliest legal
  // start.
  task automatic schedule_streams(input int v, input int slack);
    automatic int start, last, swap, prev_swap, first_edge, last_edge, edge_n;
    for (int t = 0; t < streams; t++) begin
      automatic int early = (t == streams - 1) ? cut[v] : 0;
      if (t == 0) begin
        swap = LEAD - 1; start = LEAD;
        for (int r = 0; r < DIM; r++) schedule_load(v, r, 0, r);
      end else begin
        if (v == DIRECT) begin
          // Row 0 is free once the last column has used it.
          first_edge = last + SPAN;
          start = first_edge + 1 + int'($urandom_range(slack)) - early;
          last_edge = start - 1;
        end else begin
          // Standby row 0 is free once the last column has swapped it in.
          first_edge = prev_swap + SPAN;
          swap = (first_edge + 1 > last) ? first_edge + 1 : last;
          swap += int'($urandom_range(slack)) - early;
          start = swap + 1 + int'($urandom_range(slack));
          last_edge = swap - 1;
        end
        for (int r = 0; r < DIM; r++) begin
          edge_n = first_edge + 2 * r;
          if (slack > 0) begin
            do edge_n = first_edge + 2 * r + int'($urandom_range(last_edge - first_edge));
            while (load_en[v][edge_n]);
          end
          schedule_load(v, edge_n, t, r);
        end
      end
      if (v == STANDBY) swap_en[v][swap] = 1;
      place_stream(v, t, start);
      last = start + stream_len[t] - 1;
      prev_swap = swap;
    end
  endtask

  // ----------------------------------------------------------------- Run

  task automatic check_result(input int v, input int n, input int k, input int c);
    automatic int row = slot_row[v][k];
    automatic logic [33:0] result = {overflow_bottom[v][c], inexact_bottom[v][c], acc_bottom[v][c]};
    automatic logic bad = 0;
    if (row < 0) begin
      if (k < idle_first) return;
      if (result !== '0) test_pe_array_standby.report_failure($sformatf(
          "DIM=%0d %s array=%0d idle slot=%0d col=%0d got=%h", DIM, run_name, v, k, c, result));
    end else begin
      got[v][row][c] = result;
      if (!run_modeled) return;
      if (result === exp[row][c])
        for (int t = 0; t < streams; t++)
          if (row >= stream_first[t] && row < stream_first[t] + stream_len[t]) begin
            stream_correct[v][t]++; stream_done[v][t] = n;
          end
      bad = row >= bad_first[v] && row <= bad_last[v] && c >= bad_col_lo[v] && c <= bad_col_hi[v];
      if ((result !== exp[row][c]) != bad) test_pe_array_standby.report_failure($sformatf(
          "DIM=%0d %s array=%0d row=%0d col=%0d got=%h reference=%h must_differ=%b",
          DIM, run_name, v, row, c, result, exp[row][c], bad));
    end
    test_pe_array_standby.report_case_done();
  endtask

  // Drive both arrays through their schedules. Idle load cycles carry random
  // data, and carry a load request when the random row number is above the last
  // row. The direct array receives a random swap input.
  task automatic run_slots();
    for (int n = 0; n < run_count + 4 * DIM; n++) begin
      rst = (n == reset_edge);
      /* verilator unroll_disable */
      for (int v = 0; v < 2; v++) begin
        automatic logic loading = n < SLOTS && load_en[v][n];
        weight_row_idx[v] = loading ? IDX_W'(load_row[v][n]) : IDX_W'($urandom);
        weight_load[v] = loading || int'(weight_row_idx[v]) >= DIM;
        weight_swap[v] = (v == DIRECT) ? 1'($urandom) : (n < SLOTS && swap_en[v][n]);
        /* verilator unroll_disable */
        for (int i = 0; i < DIM; i++) begin
          automatic int k = n - 2 * i;
          automatic int row = (k >= 0 && k < run_count) ? slot_row[v][k] : -1;
          weight_row[v][i] = loading ? tile[load_tile[v][n]][load_row[v][n]][i] : random_bf16();
          a_left[v][i] = (row >= 0) ? act[row][i] : '0;
          acc_top[v][i] = (row >= 0) ? top[row][i] : '0;
          // Column i of slot k is visible ahead of edge k + 2*DIM + 2*i.
          k = n - 2 * DIM - 2 * i;
          if (k >= 0 && k < run_count) check_result(v, n, k, i);
        end
      end
      @(negedge clk);
    end
  endtask

  task automatic compare_arrays();
    for (int k = 0; k < run_rows; k++) for (int c = 0; c < DIM; c++) begin
      if (got[DIRECT][k][c] !== got[STANDBY][k][c]) test_pe_array_standby.report_failure($sformatf(
          "DIM=%0d %s row=%0d col=%0d direct=%h standby=%h",
          DIM, run_name, k, c, got[DIRECT][k][c], got[STANDBY][k][c]));
      test_pe_array_standby.report_case_done();
    end
  endtask

  // Compare the documented cycle counts with the spacing between the final
  // correct results of the streams. Every result in every stream must be
  // correct. prepare_cut shows that the next tighter schedule fails.
  task automatic check_cycles(input int length, input logic print);
    automatic int predicted [0:1];
    automatic int total [0:1];
    predicted[DIRECT] = length + 2 * (DIM - 1);
    predicted[STANDBY] = (length > 2 * DIM - 1) ? length : 2 * DIM - 1;
    for (int v = 0; v < 2; v++) begin
      for (int t = 0; t < streams; t++)
        if (stream_correct[v][t] != length * DIM) test_pe_array_standby.report_failure($sformatf(
            "DIM=%0d %s array=%0d stream=%0d has %0d correct results of %0d",
            DIM, run_name, v, t, stream_correct[v][t], length * DIM));
      total[v] = stream_done[v][streams-1] - stream_done[v][0];
      if (total[v] != predicted[v] * (streams - 1)) test_pe_array_standby.report_failure($sformatf(
          "DIM=%0d %s array=%0d took %0d cycles for %0d tiles, predicted %0d per tile",
          DIM, run_name, v, total[v], streams - 1, predicted[v]));
      test_pe_array_standby.report_case_done();
    end
    if (print) test_pe_array_standby.report_line($sformatf("%4d %4d %7.1f (%3d) %7.1f (%3d)",
        DIM, length, real'(total[DIRECT]) / (streams - 1), predicted[DIRECT],
        real'(total[STANDBY]) / (streams - 1), predicted[STANDBY]));
  endtask

  // --------------------------------------------------------------- Tests

  // Streams of M activation rows at full speed, for M = 4, 16, 64, and 256 and
  // for each kind of data.
  task automatic prepare_throughput(input int id);
    automatic int length = 4 << (2 * (id / 3));
    clear_run($sformatf("throughput M=%0d data=%0d", length, id % 3));
    repeat (4) add_stream(length);
  endtask

  // One activation row per weight tile, the tightest swap spacing.
  task automatic prepare_single_rows();
    clear_run("single rows");
    repeat (TILES) add_stream(1);
  endtask

  task automatic prepare_random_windows();
    clear_run("random windows");
    repeat (TILES) add_stream(1 + int'($urandom_range(3 * DIM)));
  endtask

  // Start the last of three streams one edge ahead of the earliest legal start,
  // for M = 1, 4, 16, 64, and 256. In the direct array every row load misses the
  // first use in column 0, which corrupts one result. In the standby array every
  // row load misses the swap in column 0, which corrupts that column for the
  // whole stream. An array whose streams already run back to back keeps its
  // legal schedule, since it accepts one activation row per cycle.
  task automatic prepare_cut(input int id);
    automatic int length = 1 << (2 * id);
    clear_run($sformatf("last stream one edge early M=%0d", length));
    repeat (3) add_stream(length);
    cut[DIRECT] = int'(DIM > 1);
    cut[STANDBY] = int'(length < 2 * DIM - 1);
    for (int v = 0; v < 2; v++) if (cut[v] != 0) begin
      bad_first[v] = stream_first[2]; bad_col_hi[v] = 0;
      bad_last[v] = (v == DIRECT) ? bad_first[v] : run_rows - 1;
    end
  endtask

  // Move one standby event by one edge from the tightest legal schedule.
  // Variants 2*r and 2*r+1 load row r of tile 2 early and late. Variants 2*DIM
  // and 2*DIM+1 swap tile 2 in early and late.
  task automatic prepare_standby_timing(input int variant);
    automatic int row = variant / 2;
    automatic int shift = (variant % 2 == 0) ? -1 : 1;
    automatic logic move_swap = row == DIM;
    automatic int swap1, swap2;
    clear_run($sformatf("%s %s", shift < 0 ? "early" : "late",
        move_swap ? "swap" : $sformatf("load row %0d", row)));
    // The longer first stream leaves the edges next to the tile 2 loads free.
    // The second stream is as short as the load window allows. A moved swap
    // gets one more activation row, so the early swap stays clear of the loads.
    add_stream(2 * DIM + 3);
    add_stream(2 * DIM - 1 + int'(move_swap));
    add_stream(2 * DIM - 1);

    swap1 = LEAD - 1 + stream_len[0];
    swap2 = swap1 + stream_len[1];
    place_stream(STANDBY, 0, LEAD);
    place_stream(STANDBY, 1, swap1 + 1);
    place_stream(STANDBY, 2, swap2 + 1);
    swap_en[STANDBY][LEAD-1] = 1;
    swap_en[STANDBY][swap1] = 1;
    swap_en[STANDBY][swap2 + (move_swap ? shift : 0)] = 1;
    for (int r = 0; r < DIM; r++) begin
      schedule_load(STANDBY, r, 0, r);
      schedule_load(STANDBY, LEAD - 1 + SPAN + 2 * r, 1, r);
      schedule_load(STANDBY, swap1 + SPAN + 2 * r + (r == row ? shift : 0), 2, r);
    end

    if (move_swap) begin
      // The activation row next to the tile change uses the wrong tile.
      bad_first[STANDBY] = (shift < 0) ? stream_first[2] - 1 : stream_first[2];
      bad_last[STANDBY] = bad_first[STANDBY];
    end else if (shift < 0) begin
      // The last column of tile 1 swaps in a weight from tile 2.
      bad_first[STANDBY] = stream_first[1]; bad_last[STANDBY] = stream_first[2] - 1;
      bad_col_lo[STANDBY] = DIM - 1;
    end else begin
      // The first column of tile 2 keeps a weight from tile 1.
      bad_first[STANDBY] = stream_first[2]; bad_last[STANDBY] = run_rows - 1;
      bad_col_hi[STANDBY] = 0;
    end
  endtask

  // Hold the swap input high through one stream. The standby tile keeps its
  // contents after a swap, so each repeat applies the same weights.
  task automatic prepare_repeated_swap();
    clear_run("repeated swap");
    add_stream(6 * DIM);
    for (int v = 0; v < 2; v++) begin
      place_stream(v, 0, LEAD);
      for (int r = 0; r < DIM; r++) schedule_load(v, r, 0, r);
    end
    for (int k = LEAD - 1; k < run_count; k++) swap_en[STANDBY][k] = 1;
  endtask

  // Fill both tiles and the swap pipeline, then reset with a load and a swap
  // requested on the same edge. Every weight must read as zero afterwards.
  // Variant 0 loads the standby tile after reset with the swap input low, which
  // exposes a surviving swap. Variant 1 swaps after reset with no load, which
  // exposes a surviving standby weight.
  task automatic prepare_reset(input int variant);
    automatic int start;
    clear_run($sformatf("reset %0d", variant));
    add_stream(4);
    reset_edge = 6 * DIM;
    start = reset_edge + 1 + 6 * DIM;
    for (int v = 0; v < 2; v++) begin
      for (int r = 0; r < DIM; r++) schedule_load(v, r, 0, r);
      schedule_load(v, reset_edge, 0, 0);
      place_stream(v, 0, start);
    end
    for (int k = DIM; k <= reset_edge; k++) swap_en[STANDBY][k] = 1;
    if (variant == 0)
      for (int r = 0; r < DIM; r++) schedule_load(STANDBY, reset_edge + DIM - r, 1, r);
    else swap_en[STANDBY][start-1] = 1;
  endtask

  // Test numbers, in run order.
  localparam int SINGLE_FIRST = 12;
  localparam int WINDOWS_FIRST = SINGLE_FIRST + 3;
  localparam int CUT = WINDOWS_FIRST + 12;
  localparam int TIMING_FIRST = CUT + 5;
  localparam int REPEATED = TIMING_FIRST + 2 * DIM + 2;
  localparam int RESET_FIRST = REPEATED + 1;
  localparam int TESTS = RESET_FIRST + 2;

  task automatic run_all();
    automatic int kind, slack;
    automatic logic both, own_schedule;
    for (int v = 0; v < 2; v++) begin
      weight_load[v] = 0; weight_swap[v] = 0; weight_row_idx[v] = '0;
      for (int i = 0; i < DIM; i++) begin
        weight_row[v][i] = '0; a_left[v][i] = '0; acc_top[v][i] = '0;
      end
    end
    run_modeled = 1;
    repeat (3) @(negedge clk);
    /* verilator unroll_disable */
    for (int id = 0; id < TESTS; id++) begin
      // kind selects integer, random, or raw data.
      kind = (id < CUT) ? id % 3 : 0;
      slack = 0; own_schedule = 0;
      both = id < CUT || id >= REPEATED;
      if (id < SINGLE_FIRST) prepare_throughput(id);
      else if (id < WINDOWS_FIRST) prepare_single_rows();
      else if (id < CUT) begin prepare_random_windows(); slack = 5; end
      else if (id < TIMING_FIRST) prepare_cut(id - CUT);
      else begin
        own_schedule = 1;
        if (id < REPEATED) prepare_standby_timing(id - TIMING_FIRST);
        else if (id < RESET_FIRST) prepare_repeated_swap();
        else prepare_reset(id - RESET_FIRST);
      end

      if (kind == 0) fill_integers();
      else if (kind == 1) fill_random();
      else fill_raw();
      if (id >= RESET_FIRST) expect_zero_weights();

      // The direct array runs a legal schedule beside the moved standby events.
      /* verilator unroll_disable */
      for (int v = 0; v < 2; v++)
        if (!own_schedule || (v == DIRECT && !both)) schedule_streams(v, slack);

      run_slots();
      if (both) compare_arrays();
      if (id < WINDOWS_FIRST && run_modeled) check_cycles(stream_len[0], id < SINGLE_FIRST && kind == 0);
    end
  endtask
endmodule
