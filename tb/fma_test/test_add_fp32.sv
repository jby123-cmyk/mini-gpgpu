`timescale 1ns/1ps
module test_add_fp32;
  logic [31:0] acc_i,acc_o; logic s_i,overflow,inexact; logic [8:0] exp_i; logic [15:0] m_i;
  integer i,d; real av,pv,sum; logic [31:0] expected;
  add_fp32 dut(.acc_i,.s_i,.exp_i,.m_i,.acc_o,.overflow,.inexact);
  `include "tb/report.svh"
  `include "tb/fma_test/fp_ref.svh"
  task automatic check(input logic [31:0] acc, input logic ps, input logic [8:0] pe, input logic [15:0] pm);
    begin
      current_case_failed=0;
      acc_i=acc; s_i=ps; exp_i=pe; m_i=pm; #1;
      if ((acc[30:23]==255 && acc[22:0]!=0) || (pe==255 && pm!=0 && !pm[15]) ||
          (acc[30:23]==255 && acc[22:0]==0 && pe==255 && pm==0 && acc[31]!=ps)) expected=32'h7fc00000;
      else if(acc[30:23]==255) expected={acc[31],8'hff,23'b0};
      else if(pe==255 && pm==0) expected={ps,8'hff,23'b0};
      else if(acc[30:23]==0 && pe==0) expected={(acc[31]&ps),31'b0};
      else if(acc[30:23]==0 && pe!=0 && pe<255 && pm[15]) expected={ps,8'(pe),pm[14:0],8'b0};
      else if(pe==0) expected=acc;
      else begin
        av=(acc[30:23]==0)?0.0:fp32_value(acc);
        if(pe==0) pv=0.0;
        else begin pv=(pm/32768.0); if(pe>=127) repeat(int'(pe)-127) pv=pv*2.0; else repeat(127-int'(pe)) pv=pv/2.0; if(ps) pv=-pv; end
        sum=av+pv; expected=real_fp32(sum);
        if(expected[30:23]==0) expected={sum<0.0,31'b0};
      end
      d=ulp_distance(acc_o,expected);
      if(expected[30:23]==255 || expected[30:23]==0) begin
        if(acc_o!==expected) report_failure($sformatf("add special mismatch acc=%h p=(%b,%h,%h) got=%h expected=%h",acc,ps,pe,pm,acc_o,expected));
      end else if(d>2) report_failure($sformatf("add mismatch acc=%h p=(%b,%h,%h) got=%h expected=%h ulp=%0d",acc,ps,pe,pm,acc_o,expected,d));
      report_case_done();
    end
  endtask
  initial begin
    report_init();
    check(0,0,0,0); check(32'h80000000,1,0,0); check(32'h7f800000,0,127,16'h8000);
    check(32'h7f800000,1,127,16'h8000); check(32'h7fc12345,0,127,16'h8000);
    check(32'h3f800000,0,255,0); check(32'h00000001,0,127,16'h8000);
    check(32'h00800000,1,126,16'hffff); check(32'h7f7fffff,0,128,16'h8000);
    check(32'h3f800000,1,127,16'h8000); check(32'h3f800000,0,127,16'h8000);
    // Halfway rounding cases with even and odd retained significands.
    check(32'h3f800000,0,103,16'h8000); // 1 + 2^-24 -> even 1.0
    check(32'h3f800001,0,103,16'h8000); // odd lower endpoint rounds upward
    check(32'hbf800000,1,103,16'h8000); // -1 - 2^-24 -> even -1.0
    check(32'hbf800001,1,103,16'h8000); // odd lower magnitude rounds upward
    for(i=0;i<3000;i=i+1) begin
      acc_i=$urandom; s_i=1'($urandom); exp_i=9'($urandom_range(1,254)); m_i={1'b1,7'($urandom),8'($urandom)};
      check(acc_i,s_i,exp_i,m_i);
    end
    report_finish();
  end
  initial begin
    $dumpfile("dump.fst");
    $dumpvars(0, test_add_fp32);
  end
endmodule
