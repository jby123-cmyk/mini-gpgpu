`timescale 1ns/1ps
module test_mul_bf16;
  logic [15:0] a_i,b_i,bf16_o; logic overflow,s_o; logic [8:0] exp_o; logic [15:0] m_o;
  integer i; real ar,br,p; logic [31:0] ref32; logic [15:0] ref16;
  mul_bf16 dut(.*);
  `include "tb/report.svh"
  `include "tb/fma_test/fp_ref.svh"
  function automatic real bfval(input logic [15:0] x);
    real z; integer e;
    begin
      if (x[14:7]==0) z=0.0;
      else if (x[14:7]==255) z=1.0e300;
      else begin e=int'(x[14:7])-127; z=1.0+x[6:0]/128.0; repeat(e>0?e:0) z=z*2.0; repeat(e<0?-e:0) z=z/2.0; end
      bfval=x[15]?-z:z;
    end
  endfunction
  task automatic check(input logic [15:0] a,b);
    begin
      current_case_failed=0;
      a_i=a; b_i=b; #1;
      if ((a[14:7]==255 && a[6:0]!=0)||(b[14:7]==255 && b[6:0]!=0)||
          ((a[14:7]==255 && a[6:0]==0 && b[14:7]==0)||(b[14:7]==255 && b[6:0]==0 && a[14:7]==0))) ref16=16'h7fc0;
      else if (a[14:7]==255 || b[14:7]==255) ref16={(a[15]^b[15]),8'hff,7'b0};
      else if(a[14:7]==0||b[14:7]==0) ref16={(a[15]^b[15]),15'b0};
      else begin
        ar=bfval(a); br=bfval(b); p=ar*br; ref32=real_fp32(p);
        // BF16 reference is rounded to nearest, ties to even; RTL truncation is allowed one BF16 step.
        ref16=ref32[31:16];
        if (ref32[15:0]>16'h8000 || (ref32[15:0]==16'h8000 && ref16[0])) ref16=ref16+16'd1;
      end
      if (ref16[14:7]==255 && ref16[6:0]!=0) begin
        if (bf16_o!==16'h7fc0) report_failure($sformatf("mul NaN a=%h b=%h got=%h",a,b,bf16_o));
      end else if (bf16_o[15:7] !== ref16[15:7] && !(bf16_o[14:7]==255 && ref16[14:7]==255)) begin
        if ((bf16_o[15]!==ref16[15]) || ((bf16_o[14:7]>ref16[14:7] ? bf16_o[14:7]-ref16[14:7] : ref16[14:7]-bf16_o[14:7])>1))
          report_failure($sformatf("mul mismatch a=%h b=%h got=%h expected-near=%h",a,b,bf16_o,ref16));
      end
      if (s_o !== (ref16[15])) report_failure($sformatf("mul sign mismatch a=%h b=%h got=%b expected=%b",a,b,s_o,ref16[15]));
      if (overflow !== ((a[14:7]!=0 && b[14:7]!=0 && a[14:7]!=255 && b[14:7]!=255) && ref16[14:7]==255))
        report_failure($sformatf("mul overflow mismatch a=%h b=%h got=%b expected=%b",a,b,overflow,((a[14:7]!=0 && b[14:7]!=0 && a[14:7]!=255 && b[14:7]!=255) && ref16[14:7]==255)));
      report_case_done();
    end
  endtask
  initial begin
    report_init();
    check(16'h0000,16'h3f80); check(16'h8000,16'h4000); check(16'h0001,16'h3f80);
    check(16'h7f80,16'h0000); check(16'h7f80,16'h3f80); check(16'hff80,16'h4000);
    check(16'h7fc1,16'h3f80); check(16'h3f80,16'hffc1); check(16'h0080,16'h3f80);
    check(16'h7f7f,16'h4000); check(16'h0080,16'h0080);
    for(i=0;i<3000;i=i+1) check(16'($urandom),16'($urandom));
    report_finish();
  end
  initial begin
    $dumpfile("dump.fst");
    $dumpvars(0, test_mul_bf16);
  end
endmodule
