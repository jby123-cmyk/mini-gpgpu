function automatic real fp32_value(input logic [31:0] x);
  /* verilator no_inline_task */
  real sig, scale;
  integer e;
  begin
    if (x[30:23] == 0) begin
      sig = x[22:0] / 8388608.0;
      e = -126;
    end else begin
      sig = 1.0 + x[22:0] / 8388608.0;
      e = int'(x[30:23]) - 127;
    end
    scale = 1.0;
    if (e >= 0) repeat (e) scale = scale * 2.0;
    else repeat (-e) scale = scale / 2.0;
    fp32_value = (x[31] ? -1.0 : 1.0) * sig * scale;
  end
endfunction

function automatic logic [31:0] real_fp32(input real value);
  /* verilator no_inline_task */
  real v, scaled, pow2, rem;
  integer e, q;
  logic signbit;
  begin
    signbit = value < 0.0;
    v = signbit ? -value : value;
    if (v == 0.0) real_fp32 = {signbit,31'b0};
    else begin
      e = 0; scaled = v;
      while (scaled >= 2.0 && e < 128) begin scaled = scaled / 2.0; e = e + 1; end
      while (scaled < 1.0 && e > -150) begin scaled = scaled * 2.0; e = e - 1; end
      if (e > 127) real_fp32 = {signbit,8'hff,23'b0};
      else if (e < -126) begin
        pow2 = 1.0; repeat (149) pow2 = pow2 / 2.0;
        scaled = v / pow2;
        q = $rtoi(scaled);
        rem = scaled - q;
        if (rem > 0.5 || (rem == 0.5 && (q % 2) != 0)) q = q + 1;
        if (q <= 0) real_fp32 = {signbit,31'b0};
        else if (q >= 8388608) real_fp32 = {signbit,8'h01,23'b0};
        else real_fp32 = {signbit,8'h00,23'(q)};
      end else begin
        scaled = (scaled - 1.0) * 8388608.0;
        q = $rtoi(scaled);
        rem = scaled - q;
        if (rem > 0.5 || (rem == 0.5 && (q % 2) != 0)) q = q + 1;
        if (q >= 8388608) begin q = 0; e = e + 1; end
        if (e > 127) real_fp32 = {signbit,8'hff,23'b0};
        else real_fp32 = {signbit,8'(e + 127),23'(q)};
      end
    end
  end
endfunction

function automatic integer ulp_distance(input logic [31:0] a, input logic [31:0] b);
  integer ia, ib;
  begin
    ia = a[31] ? (32'h80000000 - a) : (32'h80000000 + a);
    ib = b[31] ? (32'h80000000 - b) : (32'h80000000 + b);
    ulp_distance = (ia >= ib) ? ia-ib : ib-ia;
  end
endfunction
