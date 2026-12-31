// Shared operand helpers for the systolic array testbenches. Include
// tb/fma_test/fp_ref.svh first.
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
