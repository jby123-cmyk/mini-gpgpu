module pe_array #(
    parameter int DIM = 4,
    // 1: hold a standby tile that loads while the current weight tile is in use.
    // 0: weight loads write the current weight tile directly.
    parameter bit StandbyTile = 1'b0,
    localparam int ROW_IDX_W = (DIM > 1) ? $clog2(DIM) : 1
) (
    input  logic clk,
    input  logic rst,
    // Weight load port: writes one array row per cycle, into the standby tile
    // when StandbyTile is set and into the current weight tile otherwise.
    input  logic weight_load_i,
    input  logic [ROW_IDX_W-1:0] weight_row_idx_i,
    input  logic [15:0] weight_row_i [0:DIM-1],
    // Makes the standby tile current. Pulses one cycle before the first
    // activation row of the new stream. Ignored when StandbyTile is clear.
    input  logic weight_swap_i,
    input  logic [15:0] a_left_i [0:DIM-1],
    input  logic [31:0] acc_top_i [0:DIM-1],
    output logic [31:0] acc_bottom_o [0:DIM-1],
    output logic [DIM-1:0] overflow_bottom_o,
    output logic [DIM-1:0] inexact_bottom_o
);
    // Two activation registers separate adjacent columns, matching the
    // two-cycle partial-sum hop through an FMA row.
    logic [15:0] a_pipe_q [0:DIM-1][0:DIM-1][0:1];
    logic [15:0] weight_q [0:DIM-1][0:DIM-1];
    logic [15:0] a_cell [0:DIM-1][0:DIM-1];

    // The partial-sum grid has DIM+1 row boundaries. Row zero is the input
    // edge, and row DIM is the output edge. Each FMA contributes its pipeline
    // latency to the downward partial-sum wavefront. The controller skews
    // activation row r by 2*r cycles and top partial-sum column c by 2*c cycles.
    logic [31:0] acc_grid [0:DIM][0:DIM-1];
    logic [DIM-1:0] overflow_grid [0:DIM-1];
    logic [DIM-1:0] inexact_grid [0:DIM-1];

    // Column status covers every FMA from the top edge down to a given row.
    // Two registers per row boundary match the FMA latency, so each flag
    // reaches the bottom edge in the same cycle as its partial sum.
    logic [DIM-1:0] overflow_col [0:DIM-1];
    logic [DIM-1:0] inexact_col [0:DIM-1];

    always_ff @(posedge clk) begin
        if (rst) begin
            for (int row = 0; row < DIM; row++) begin
                for (int col = 0; col < DIM; col++) begin
                    a_pipe_q[row][col][0] <= '0;
                    a_pipe_q[row][col][1] <= '0;
                end
            end
        end else begin
            for (int row = 0; row < DIM; row++) begin
                a_pipe_q[row][0][0] <= a_left_i[row];
                a_pipe_q[row][0][1] <= a_pipe_q[row][0][0];
                for (int col = 1; col < DIM; col++) begin
                    a_pipe_q[row][col][0] <= a_pipe_q[row][col-1][1];
                    a_pipe_q[row][col][1] <= a_pipe_q[row][col][0];
                end
            end
        end
    end

    // Weight timing is scheduled by the controller around the activation rows
    // still in the array; see docs/systolic_array/pe_array.md.
    generate
        if (StandbyTile) begin : gen_standby_tile
            logic [15:0] standby_q [0:DIM-1][0:DIM-1];
            // Cell (row, col) sees an activation row 2*(row+col) cycles after
            // cell (0, 0), so all cells on one diagonal share a swap signal.
            logic [2*DIM-2:0] swap_diag;

            assign swap_diag[0] = weight_swap_i;

            for (genvar diag = 1; diag < 2 * DIM - 1; diag++) begin : gen_swap_hop
                logic [1:0] swap_pipe_q;

                always_ff @(posedge clk) begin
                    if (rst) swap_pipe_q <= '0;
                    else swap_pipe_q <= {swap_pipe_q[0], swap_diag[diag-1]};
                end

                assign swap_diag[diag] = swap_pipe_q[1];
            end

            // A cell that swaps on the same edge as a load to its row takes the
            // standby weight held before that load.
            always_ff @(posedge clk) begin
                for (int row = 0; row < DIM; row++) begin
                    for (int col = 0; col < DIM; col++) begin
                        if (rst) begin
                            standby_q[row][col] <= '0;
                            weight_q[row][col] <= '0;
                        end else begin
                            if (weight_load_i && (weight_row_idx_i == ROW_IDX_W'(row))) begin
                                standby_q[row][col] <= weight_row_i[col];
                            end
                            if (swap_diag[row+col]) begin
                                weight_q[row][col] <= standby_q[row][col];
                            end
                        end
                    end
                end
            end
        end else begin : gen_direct_load
            logic unused_weight_swap;
            assign unused_weight_swap = weight_swap_i;

            // A loaded row takes effect for operands sampled on the next edge.
            always_ff @(posedge clk) begin
                for (int row = 0; row < DIM; row++) begin
                    for (int col = 0; col < DIM; col++) begin
                        if (rst) begin
                            weight_q[row][col] <= '0;
                        end else if (weight_load_i && (weight_row_idx_i == ROW_IDX_W'(row))) begin
                            weight_q[row][col] <= weight_row_i[col];
                        end
                    end
                end
            end
        end

        for (genvar row = 0; row < DIM; row++) begin : gen_row
            for (genvar col = 0; col < DIM; col++) begin : gen_col
                if (col == 0) begin : gen_left_edge
                    assign a_cell[row][col] = a_left_i[row];
                end else begin : gen_activation_hop
                    assign a_cell[row][col] = a_pipe_q[row][col-1][1];
                end

                fma_unit u_fma (
                    .clk      (clk),
                    .rst      (rst),
                    .a_i      (a_cell[row][col]),
                    .b_i      (weight_q[row][col]),
                    .acc_i    (acc_grid[row][col]),
                    .acc_o    (acc_grid[row+1][col]),
                    .overflow (overflow_grid[row][col]),
                    .inexact  (inexact_grid[row][col])
                );
            end
        end

        assign overflow_col[0] = overflow_grid[0];
        assign inexact_col[0] = inexact_grid[0];

        for (genvar row = 1; row < DIM; row++) begin : gen_status_hop
            logic [DIM-1:0] overflow_pipe_q [0:1];
            logic [DIM-1:0] inexact_pipe_q [0:1];

            // Delay the status from the row above by one partial-sum hop.
            always_ff @(posedge clk) begin
                if (rst) begin
                    overflow_pipe_q[0] <= '0;
                    overflow_pipe_q[1] <= '0;
                    inexact_pipe_q[0] <= '0;
                    inexact_pipe_q[1] <= '0;
                end else begin
                    overflow_pipe_q[0] <= overflow_col[row-1];
                    overflow_pipe_q[1] <= overflow_pipe_q[0];
                    inexact_pipe_q[0] <= inexact_col[row-1];
                    inexact_pipe_q[1] <= inexact_pipe_q[0];
                end
            end

            assign overflow_col[row] = overflow_pipe_q[1] | overflow_grid[row];
            assign inexact_col[row] = inexact_pipe_q[1] | inexact_grid[row];
        end

        for (genvar col = 0; col < DIM; col++) begin : gen_array_edges
            assign acc_grid[0][col] = acc_top_i[col];
            assign acc_bottom_o[col] = acc_grid[DIM][col];
            assign overflow_bottom_o[col] = overflow_col[DIM-1][col];
            assign inexact_bottom_o[col] = inexact_col[DIM-1][col];
        end
    endgenerate
endmodule
