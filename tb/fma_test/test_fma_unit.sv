`timescale 1ns/1ps
module test_fma_unit;
  logic clk=0,rst=1,overflow,inexact;
  logic [15:0] a_i,b_i; logic [31:0] acc_i,acc_o;
  integer i,d,product_exp; real av,bv,pv,total; logic product_zero; logic [31:0] expected;
  fma_unit dut(.*);
  `include "tb/report.svh"
  `include "tb/fma_test/fp_ref.svh"
  always #5 clk=~clk;
  function automatic real bfval(input logic [15:0] x);
    real z; integer e;
    begin
      if(x[14:7]==0) z=0.0;
      else begin e=int'(x[14:7])-127; z=1.0+x[6:0]/128.0; repeat(e>0?e:0) z=z*2.0; repeat(e<0?-e:0) z=z/2.0; end
      bfval=x[15]?-z:z;
    end
  endfunction
  // Present a and b for one clock edge, then acc for the next edge. Each port
  // carries random data on the edge that belongs to the other operands.
  task automatic drive(input logic [15:0] a,b,input logic [31:0] acc);
    begin
      @(negedge clk); a_i=a; b_i=b; acc_i=$urandom;
      @(negedge clk); a_i=16'($urandom); b_i=16'($urandom); acc_i=acc;
    end
  endtask
  task automatic run(input logic [15:0] a,b,input logic [31:0] acc);
    begin
      drive(a,b,acc);
      if ((a[14:7]==255 && a[6:0]!=0)||(b[14:7]==255 && b[6:0]!=0)||
          ((a[14:7]==255 && a[6:0]==0 && b[14:7]==0)||(b[14:7]==255 && b[6:0]==0 && a[14:7]==0))) expected=32'h7fc00000;
      else if((a[14:7]==255)||(b[14:7]==255)) begin
        if ((a[14:7]==255 && b[14:7]==0)||(b[14:7]==255 && a[14:7]==0)) expected=32'h7fc00000;
        else if(acc[30:23]==255 && acc[22:0]!=0) expected=32'h7fc00000;
        else if(acc[30:23]==255 && acc[22:0]==0 && acc[31]!=(a[15]^b[15])) expected=32'h7fc00000;
        else if(acc[30:23]==255) expected={acc[31],8'hff,23'b0};
        else expected={(a[15]^b[15]),8'hff,23'b0};
      end else if(acc[30:23]==255) expected=(acc[22:0]!=0)?32'h7fc00000:{acc[31],8'hff,23'b0};
      else begin
        av=(a[14:7]==0)?0.0:bfval(a); bv=(b[14:7]==0)?0.0:bfval(b); pv=av*bv;
        product_exp=int'(a[14:7])+int'(b[14:7])-127;
        if ((1.0+a[6:0]/128.0)*(1.0+b[6:0]/128.0)>=2.0) product_exp=product_exp+1;
        product_zero=(a[14:7]==0 || b[14:7]==0 || product_exp<=0);
        if(product_zero) pv=0.0;
        if(acc[30:23]==0 && product_zero) expected={(acc[31]&(a[15]^b[15])),31'b0};
        else begin
          total=((acc[30:23]==0)?0.0:fp32_value(acc))+pv;
          expected=real_fp32(total);
          if(expected[30:23]==0) expected={total<0.0,31'b0};
        end
      end
      @(posedge clk); #1;
      d=ulp_distance(acc_o,expected);
      if(expected[30:23]==255 || expected[30:23]==0) begin
        if(acc_o!==expected) report_failure($sformatf("FMA special mismatch a=%h b=%h acc=%h got=%h expected=%h",a,b,acc,acc_o,expected));
      end else if(d>0) report_failure($sformatf("FMA mismatch a=%h b=%h acc=%h got=%h expected=%h ulp=%0d",a,b,acc,acc_o,expected,d));
      report_case_done();
    end
  endtask
  // Requires a bit-exact result and both status flags.
  task automatic run_exact(input logic [15:0] a,b,input logic [31:0] acc,exp_acc,input logic exp_overflow,exp_inexact);
    begin
      drive(a,b,acc);
      @(posedge clk); #1;
      if(acc_o!==exp_acc || overflow!==exp_overflow || inexact!==exp_inexact)
        report_failure($sformatf("FMA exact mismatch a=%h b=%h acc=%h got=%h ovf=%b inx=%b expected=%h ovf=%b inx=%b",a,b,acc,acc_o,overflow,inexact,exp_acc,exp_overflow,exp_inexact));
      report_case_done();
    end
  endtask
  initial begin
    report_init();
    repeat(2) @(posedge clk); @(negedge clk); rst=0;
    run(16'h0000,16'h3f80,0); run(16'h8000,16'h4000,32'h80000000);
    run(16'h7f80,16'h0000,32'h3f800000); run(16'h7f80,16'h3f80,0);
    run(16'h7fc1,16'h3f80,32'h3f800000); run(16'h3f80,16'h3f80,32'h7f800000);
    run(16'h3f80,16'h3f80,32'hff800000); run(16'h0080,16'h0080,32'h00000000);
    run(16'h7f7f,16'h4000,32'h7f7fffff);
    // Exact halfway additions: even lower endpoint, odd lower endpoint,
    // negative results, and values immediately below/above the midpoint.
    run(16'h3f80,16'h3380,32'h3f800000); // 1 + 2^-24 -> 1 (even)
    run(16'h3f80,16'h3380,32'h3f800001); // odd lower endpoint -> 3f800002
    run(16'h3f80,16'h3380,32'hbf800000); // -1 + 2^-24 is exactly representable
    run(16'hbf80,16'h3380,32'hbf800000); // -1 - 2^-24 -> -1 (even)
    run(16'hbf80,16'h3380,32'hbf800001); // odd lower magnitude -> bf800002
    run(16'h3f80,16'h3381,32'h3f800000); // just above halfway rounds up
    run(16'h3f80,16'h337f,32'h3f800000); // just below halfway rounds down
    // The sum carries out, and the normalizing right shift moves a one into sticky.
    run_exact(16'h3488,16'h3f80,32'h3fffffff,32'h40000001,1'b0,1'b1); // just above halfway rounds up
    run_exact(16'h3410,16'h3f80,32'h3fffffff,32'h40000000,1'b0,1'b1); // small discarded remainder sets inexact
    run_exact(16'hb488,16'h3f80,32'hbfffffff,32'hc0000001,1'b0,1'b1); // negative counterpart
    run_exact(16'h3480,16'h3f80,32'h3fffffff,32'h40000000,1'b0,1'b1); // exact halfway stays even
    run_exact(16'h3400,16'h3f80,32'h3fffffff,32'h40000000,1'b0,1'b0); // exact carry leaves inexact clear
    // Range events in the adder.
    run_exact(16'h7f00,16'h3f80,32'h7f7fffff,32'h7f800000,1'b1,1'b1); // finite sum overflows
    run_exact(16'h7f00,16'h4000,32'h00000000,32'h7f800000,1'b1,1'b1); // product overflows with zero accumulator
    run_exact(16'h8080,16'h3f80,32'h00800001,32'h00000000,1'b0,1'b1); // tiny sum flushes to zero
    // Values flushed ahead of the addition leave both flags clear.
    run_exact(16'h0001,16'h3f80,32'h3f800000,32'h3f800000,1'b0,1'b0); // subnormal operand
    run_exact(16'h0d80,16'h0d80,32'h3f800000,32'h3f800000,1'b0,1'b0); // product below range
    run_exact(16'h0000,16'h3f80,32'h00000001,32'h00000000,1'b0,1'b0); // subnormal accumulator, zero product
    run_exact(16'h3f80,16'h3f80,32'h00000001,32'h3f800000,1'b0,1'b0); // subnormal accumulator, finite product
    for(i=0;i<3000;i=i+1) run(16'($urandom),16'($urandom),$urandom);
    report_finish();
  end
  initial begin
    $dumpfile("dump.fst");
    $dumpvars(0, test_fma_unit);
  end
endmodule
