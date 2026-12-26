// top level clocked wrapper
module fma_unit (input logic clk, rst,
                 input logic [15:0] a_i,
                 input logic [15:0] b_i,
                 input logic [31:0] acc_i,
                 output logic [31:0] acc_o,
                 output logic overflow,
                 output logic inexact);
    logic s_mid_q, s_mid_d;
    logic [8:0] exp_mid_q, exp_mid_d;
    logic [15:0] m_mid_q, m_mid_d;

    mul_bf16 u_mul (.a_i(a_i), .b_i(b_i), .s_o(s_mid_d), .exp_o(exp_mid_d), .m_o(m_mid_d));

    logic [31:0] acc_q, acc_d;
    logic overflow_d, inexact_d;

    add_fp32 u_add (.acc_i(acc_q), .s_i(s_mid_q), .exp_i(exp_mid_q), .m_i(m_mid_q),
                    .acc_o(acc_d), .overflow(overflow_d), .inexact(inexact_d));

    always_ff @(posedge clk) begin
        if (rst) begin
            s_mid_q <= 1'b0;
            exp_mid_q <= 9'b0;
            m_mid_q <= 16'b0;
            acc_q <= 32'b0;
            acc_o <= 32'b0;
            overflow <= 1'b0;
            inexact <= 1'b0;
        end else begin 
            acc_q <= acc_i;
            s_mid_q <= s_mid_d;
            exp_mid_q <= exp_mid_d;
            m_mid_q <= m_mid_d;
            acc_o <= acc_d;
            overflow <= overflow_d;
            inexact <= inexact_d;
        end
    end 
endmodule

module mul_bf16 (input logic [15:0] a_i, 
                 input logic [15:0] b_i,

                `ifdef TESTMODE
                    output logic [15:0] bf16_o, // bf16 output 
                    output logic overflow,
                `endif

                 output logic s_o, 
                 output logic [8:0] exp_o,
                 output logic [15:0] m_o
);
    // BF16 classes. This datapath flushes input subnormals to signed zero.
    logic s_a, s_b;
    logic [7:0] exp_a, exp_b;
    logic [6:0] frac_a, frac_b;
    logic a_nan, b_nan, a_inf, b_inf, a_zero, b_zero;
    logic special_sign;
    logic [8:0] special_exp;
    logic [15:0] special_mantissa;
    logic [7:0] m_a, m_b;
    logic [9:0] exp_int;
    logic [15:0] m_int, m_norm;
    logic [9:0] exp_norm;
    logic s_result;

    assign s_a = a_i[15];
    assign s_b = b_i[15];
    assign exp_a = a_i[14:7];
    assign exp_b = b_i[14:7];
    assign frac_a = a_i[6:0];
    assign frac_b = b_i[6:0];
    assign m_a = {1'b1, frac_a};
    assign m_b = {1'b1, frac_b};
    assign exp_int = {2'b0, exp_a} + {2'b0, exp_b} - 10'd127;
    assign m_int = m_a * m_b;
    assign exp_norm = m_int[15] ? (exp_int + 10'd1) : exp_int;
    assign m_norm = m_int[15] ? m_int : {m_int[14:0], 1'b0};
    assign s_result = s_a ^ s_b;

    // exp=255,m=0 denotes infinity; exp=255,m!=0 denotes canonical qNaN.
    // The checker owns BF16 classification and intermediate special encodings.
    bf16_mul_special_check u_special_check (
        .a_i(a_i), .b_i(b_i), .finite_sign_i(s_result),
        .finite_exp_i(exp_norm), .finite_m_i(m_norm),
        .a_nan_o(a_nan), .b_nan_o(b_nan), .a_inf_o(a_inf), .b_inf_o(b_inf),
        .a_zero_o(a_zero), .b_zero_o(b_zero), .sign_o(special_sign),
        .exp_o(special_exp), .m_o(special_mantissa)
    );
    assign s_o = special_sign;
    assign exp_o = special_exp;
    assign m_o = special_mantissa;

    `ifdef TESTMODE
        assign bf16_o = (a_nan || b_nan || ((a_inf || b_inf) && (a_zero || b_zero))) ? 16'h7fc0 :
                        (a_inf || b_inf) ? {s_result, 8'hff, 7'b0} :
                        (a_zero || b_zero || exp_norm[9] || (exp_norm == 10'd0)) ? {s_result, 15'b0} :
                        (exp_norm >= 10'd255) ? {s_result, 8'hff, 7'b0} :
                        {s_result, exp_norm[7:0], m_norm[14:8]};
        assign overflow = !(a_nan || b_nan || a_inf || b_inf || a_zero || b_zero)
                       && !exp_norm[9] && (exp_norm >= 10'd255);
    `endif  
endmodule 

// BF16 input classifier and special-result encoder for mul_bf16. Subnormals
// follow the multiplier's flush-to-zero policy.
module bf16_mul_special_check (
    input  logic [15:0] a_i,
    input  logic [15:0] b_i,
    input  logic        finite_sign_i,
    input  logic [9:0]  finite_exp_i,
    input  logic [15:0] finite_m_i,
    output logic        a_nan_o,
    output logic        b_nan_o,
    output logic        a_inf_o,
    output logic        b_inf_o,
    output logic        a_zero_o,
    output logic        b_zero_o,
    output logic        sign_o,
    output logic [8:0]  exp_o,
    output logic [15:0] m_o
);
    logic invalid_inf_zero;

    assign a_nan_o = (a_i[14:7] == 8'hff) && (a_i[6:0] != 0);
    assign b_nan_o = (b_i[14:7] == 8'hff) && (b_i[6:0] != 0);
    assign a_inf_o = (a_i[14:7] == 8'hff) && (a_i[6:0] == 0);
    assign b_inf_o = (b_i[14:7] == 8'hff) && (b_i[6:0] == 0);
    // Includes signed zero and subnormal operands (flush-to-zero policy).
    assign a_zero_o = (a_i[14:7] == 0);
    assign b_zero_o = (b_i[14:7] == 0);
    assign invalid_inf_zero = (a_inf_o && b_zero_o) || (b_inf_o && a_zero_o);

    always_comb begin
        sign_o = finite_sign_i;
        exp_o = finite_exp_i[8:0];
        m_o = finite_m_i;
        if (a_nan_o || b_nan_o || invalid_inf_zero) begin
            sign_o = 1'b0;
            exp_o = 9'h0ff;
            m_o = 16'h4000;
        end else if (a_inf_o || b_inf_o) begin
            exp_o = 9'h0ff;
            m_o = 16'h0000;
        end else if (a_zero_o || b_zero_o || finite_exp_i[9] || (finite_exp_i == 0)) begin
            exp_o = 9'd0;
            m_o = 16'h0000;
        end
    end
endmodule

// FP32 accumulate stage for mul_bf16 product (s_i, exp_i[8:0], m_i[15:0]).
// Fixed-point layout in 26-bit signed mantissas: hidden/leading 1 at bit 23.
//   acc:  {0, 01, frac[22:0]}
//   prod: {0, 0, m_i[15:0], 8'b0}  // m_i already has leading 1 at [15]
module add_fp32 (
    input  logic [31:0] acc_i,
    input  logic        s_i,
    input  logic [8:0]  exp_i,
    input  logic [15:0] m_i,
    `ifdef TESTMODE
        output logic [15:0] bf16_i,
        output logic bf16_overflow,
    `endif
    output logic [31:0] acc_o,
    output logic        overflow,
    output logic        inexact
);
    localparam int NORM_BIT = 23;

    // -------------------------------------------------------------------------
    // Input unpacking
    // -------------------------------------------------------------------------
    logic        s_acc;
    logic [8:0]  exp_acc;
    // Keep three extra bits through alignment: guard, round, and sticky.
    // The sticky bit jams every discarded low bit into bit 0, so alignment
    // never silently rounds a negative operand toward -infinity.
    logic [28:0] m_acc_ext, m_i_ext;
    logic [28:0] m_large_mag, m_small_mag, m_small_sh;
    logic [29:0] m_large_ext, m_small_ext;
    logic [29:0] m_large_signed, m_small_signed;

    assign s_acc     = acc_i[31];
    assign exp_acc   = {1'b0, acc_i[30:23]};
    assign m_acc_ext = {1'b0, 2'b01, acc_i[22:0], 3'b000};
    assign m_i_ext   = {2'b00, m_i, 8'b0, 3'b000};

    // -------------------------------------------------------------------------
    // Compare exponents
    // -------------------------------------------------------------------------
    logic       acc_lt_i;
    logic [8:0] shift_raw;
    logic [8:0] shift_amt;
    logic [8:0] exp_large;
    logic       s_large, s_small;

    assign acc_lt_i  = exp_acc < exp_i;
    assign shift_raw = acc_lt_i ? (exp_i - exp_acc) : (exp_acc - exp_i);
    assign shift_amt = shift_raw;

    assign exp_large  = acc_lt_i ? exp_i : exp_acc;
    assign m_large_mag = acc_lt_i ? m_i_ext : m_acc_ext;
    assign m_small_mag = acc_lt_i ? m_acc_ext : m_i_ext;
    assign s_large     = acc_lt_i ? s_i : s_acc;
    assign s_small     = acc_lt_i ? s_acc : s_i;

    // Right-shift-jam the smaller magnitude. Any one bits shifted out are
    // represented by a one in bit 0 (the sticky bit).
    always_comb begin
        m_small_sh = '0;
        if (shift_amt == 0) begin
            m_small_sh = m_small_mag;
        end else if (shift_amt < 9'd29) begin
            m_small_sh = m_small_mag >> shift_amt;
            for (int j = 0; j < 29; j++) begin
                if (j < shift_amt && m_small_mag[j]) m_small_sh[0] = 1'b1;
            end
        end else begin
            m_small_sh[0] = |m_small_mag;
        end
    end

    assign m_large_ext = {1'b0, m_large_mag};
    assign m_small_ext = {1'b0, m_small_sh};
    assign m_large_signed = s_large ? (~m_large_ext + 30'd1) : m_large_ext;
    assign m_small_signed = s_small ? (~m_small_ext + 30'd1) : m_small_ext;

    // -------------------------------------------------------------------------
    // Signed add
    // -------------------------------------------------------------------------
    logic [29:0] m_sum, m_mag;
    logic        s_o;
    logic        zero_m;

    assign m_sum  = m_large_signed + m_small_signed;
    assign s_o    = m_sum[29];
    assign m_mag  = s_o ? (~m_sum + 30'd1) : m_sum;
    assign zero_m = ~|m_mag;

    // -------------------------------------------------------------------------
    // Normalize the absolute sum, so find the leading one after sign handling.
    // The signed sum's top bit is always set for negative values and cannot
    // serve as the magnitude's leading-one position.
    // -------------------------------------------------------------------------
    logic [4:0]  lead_idx, norm_sh;
    logic [29:0] m_norm;
    logic        found_lead;
    logic [9:0]  exp_full;
    logic [9:0]  exp_rounded;
    logic [22:0] frac;
    logic [24:0] significand_rounded;
    logic        round_up;
    logic        underflow;
    logic        acc_nan, acc_inf, acc_zero;
    logic        prod_nan, prod_inf, prod_zero;

    fp32_add_special_check u_special_check (
        .acc_i(acc_i), .exp_i(exp_i), .m_i(m_i),
        .acc_nan_o(acc_nan), .acc_inf_o(acc_inf), .acc_zero_o(acc_zero),
        .prod_nan_o(prod_nan), .prod_inf_o(prod_inf), .prod_zero_o(prod_zero)
    );

    `ifdef TESTMODE
        assign bf16_i = prod_nan ? 16'h7fc0 :
                        prod_inf ? {s_i, 8'hff, 7'b0} :
                        prod_zero ? {s_i, 15'b0} :
                        (exp_i >= 9'd255) ? {s_i, 8'hff, 7'b0} :
                        {s_i, exp_i[7:0], m_i[14:8]};
        assign bf16_overflow = !prod_nan && !prod_inf && !prod_zero &&
                               (exp_i >= 9'd255);
    `endif

    always_comb begin
        lead_idx = '0;
        found_lead = 1'b0;
        for (int k = 29; k >= 0; k--) begin
            if (!found_lead && m_mag[k]) begin
                lead_idx = 5'(k);
                found_lead = 1'b1;
            end
        end
    end

    always_comb begin
        m_norm   = '0;
        norm_sh  = '0;
        exp_full = {1'b0, exp_large};
        if (zero_m) begin
            // leave zeros
        end else if (lead_idx >= 5'(NORM_BIT + 3)) begin
            // carry / too far left → shift right
            norm_sh  = lead_idx - 5'(NORM_BIT + 3);
            m_norm   = m_mag >> norm_sh;
            exp_full = {1'b0, exp_large} + 10'(norm_sh);
        end else begin
            // cancellation / too far right → shift left
            norm_sh  = 5'(NORM_BIT + 3) - lead_idx;
            m_norm   = m_mag << norm_sh;
            exp_full = {1'b0, exp_large} - 10'(norm_sh);
        end
    end

    // Round to nearest, ties to even using the retained guard/round/sticky
    // bits. A rounding carry renormalizes and increments the exponent.
    assign round_up = m_norm[2] & (m_norm[1] | m_norm[0] | m_norm[3]);
    assign significand_rounded = {1'b0, m_norm[26:3]} + 25'(round_up);
    assign exp_rounded = exp_full + 10'(significand_rounded[24]);
    always_comb begin
        frac = significand_rounded[22:0];
        if (significand_rounded[24]) begin
            frac = 23'b0;
        end
    end

    assign underflow = ~zero_m & (exp_rounded[9] || (exp_rounded == 10'd0));

    always_comb begin
        acc_o = 32'h0000_0000;
        overflow = 1'b0;
        inexact = 1'b0;

        // NaNs are canonicalized to positive quiet NaN.
        if (acc_nan || prod_nan || (acc_inf && prod_inf && (s_acc != s_i))) begin
            acc_o = 32'h7fc0_0000;
        end else if (acc_inf) begin
            acc_o = {s_acc, 8'hff, 23'b0};
        end else if (prod_inf) begin
            acc_o = {s_i, 8'hff, 23'b0};
        end else if (acc_zero && prod_zero) begin
            // Under round-to-nearest, only -0 + -0 produces -0.
            acc_o = {(s_acc & s_i), 31'b0};
        end else if (acc_zero) begin
            // Exact placement of the 16-bit product significand into FP32.
            if (exp_i == 0) begin
                acc_o = {s_i, 31'b0};
            end else if (exp_i >= 9'd255) begin
                acc_o = {s_i, 8'hff, 23'b0};
                overflow = 1'b1;
                inexact = 1'b1;
            end else begin
                acc_o = {s_i, exp_i[7:0], m_i[14:0], 8'b0};
            end
        end else if (prod_zero) begin
            // Adding signed zero leaves a finite accumulator unchanged.
            acc_o = acc_i;
        end else if (zero_m || underflow) begin
            acc_o = {s_o, 31'b0};
            // FTZ turns every nonzero tiny result into zero (inexact).
            inexact = !zero_m;
        end else if (exp_rounded >= 10'd255) begin
            acc_o = {s_o, 8'hff, 23'b0};
            overflow = 1'b1;
            inexact = 1'b1;
        end else begin
            acc_o = {s_o, exp_rounded[7:0], frac};
            inexact = |m_norm[2:0];
        end
    end
endmodule

// Operand classification is kept separate from finite arithmetic so special
// encodings and the datapath have a clear boundary.
module fp32_add_special_check (
    input  logic [31:0] acc_i,
    input  logic [8:0]  exp_i,
    input  logic [15:0] m_i,
    output logic acc_nan_o,
    output logic acc_inf_o,
    output logic acc_zero_o,
    output logic prod_nan_o,
    output logic prod_inf_o,
    output logic prod_zero_o
);
    assign acc_nan_o  = (acc_i[30:23] == 8'hff) && (acc_i[22:0] != 0);
    assign acc_inf_o  = (acc_i[30:23] == 8'hff) && (acc_i[22:0] == 0);
    // The design flushes FP32 accumulator subnormals to signed zero.
    assign acc_zero_o = (acc_i[30:23] == 8'h00);
    // Product NaNs use a marker without the finite product's leading bit.
    assign prod_nan_o  = (exp_i == 9'h0ff) && (m_i != 0) && !m_i[15];
    assign prod_inf_o  = (exp_i == 9'h0ff) && (m_i == 0);
    // exp=0 products were flushed by mul_bf16.
    assign prod_zero_o = (exp_i == 9'd0);
endmodule

// Leading-zero anticipator for the signed fixed-point adder. A Kogge-Stone
// style parallel-prefix tree computes carry information in log2(30) levels;
// the predicted sum and its leading position are formed alongside m_sum.
module lza30 (
    input  logic [29:0] a_i,
    input  logic [29:0] b_i,
    output logic [29:0] sum_pred_o,
    output logic [4:0]  lead_idx_o
);
    localparam int LEVELS = 5;
    logic [29:0] p_tree [0:LEVELS];
    logic [29:0] g_tree [0:LEVELS];
    logic [29:0] carry;
    logic found;

    assign p_tree[0] = a_i ^ b_i;
    assign g_tree[0] = a_i & b_i;

    for (genvar level = 0; level < LEVELS; level++) begin : gen_prefix_level
        localparam int DIST = 1 << level;
        for (genvar bit_idx = 0; bit_idx < 30; bit_idx++) begin : gen_prefix_bit
            if (bit_idx >= DIST) begin : gen_combine
                assign g_tree[level+1][bit_idx] =
                    g_tree[level][bit_idx] |
                    (p_tree[level][bit_idx] & g_tree[level][bit_idx-DIST]);
                assign p_tree[level+1][bit_idx] =
                    p_tree[level][bit_idx] & p_tree[level][bit_idx-DIST];
            end else begin : gen_forward
                assign g_tree[level+1][bit_idx] = g_tree[level][bit_idx];
                assign p_tree[level+1][bit_idx] = p_tree[level][bit_idx];
            end
        end
    end

    always_comb begin
        carry = '0;
        for (int i = 1; i < 30; i++) carry[i] = g_tree[LEVELS][i-1];
        sum_pred_o = p_tree[0] ^ carry;
        lead_idx_o = 5'd0;
        found = 1'b0;
        for (int i = 29; i >= 0; i--) begin
            if (!found && sum_pred_o[i]) begin
                lead_idx_o = 5'(i);
                found = 1'b1;
            end
        end
    end
endmodule
