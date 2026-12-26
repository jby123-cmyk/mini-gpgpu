integer report_fd;
integer case_total;
integer case_passed;
integer case_failed;
integer current_case_failed;
string report_path;

task automatic report_init;
  begin
    case_total=0; case_passed=0; case_failed=0; current_case_failed=0;
    if (!$value$plusargs("REPORT=%s", report_path)) report_path="report.txt";
    report_fd=$fopen(report_path,"w");
    if (report_fd==0) $fatal(1,"cannot open report file: %s",report_path);
  end
endtask

task automatic report_failure(input string message);
  begin
    current_case_failed=1;
    $fdisplay(report_fd,"FAIL: %s",message);
  end
endtask

task automatic report_case_done;
  begin
    case_total=case_total+1;
    if (current_case_failed!=0) case_failed=case_failed+1;
    else case_passed=case_passed+1;
    current_case_failed=0;
  end
endtask

task automatic report_finish;
  begin
    $fdisplay(report_fd,"\nSummary: %0d passed / %0d total (%0d failed)",case_passed,case_total,case_failed);
    $fclose(report_fd);
    $display("Report: %s",report_path);
    if (case_failed!=0) $fatal(1,"%0d of %0d test cases failed; see %s",case_failed,case_total,report_path);
    $finish;
  end
endtask
