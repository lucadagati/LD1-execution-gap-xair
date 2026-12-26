`timescale 1ns/1ps
// RTL testbench of hwplc: drives the UART protocol and checks the cell_ctl.st semantics.
module tb;
    localparam DIV = 8, SCAN = 3000;
    reg clk = 0; always #5 clk = ~clk;
    reg rx = 1; wire tx; reg [1:0] btn = 0; wire [3:0] led; wire [1:0] ja;
    top #(.DIV(DIV), .SCAN_CYC(SCAN)) dut (.clk(clk), .btn(btn), .led(led), .uart_rx(rx), .uart_tx(tx), .ja(ja));
    integer errors = 0;

    task send(input [7:0] b); integer i; begin
        rx = 0; repeat (DIV) @(posedge clk);
        for (i = 0; i < 8; i = i + 1) begin rx = b[i]; repeat (DIV) @(posedge clk); end
        rx = 1; repeat (DIV) @(posedge clk);
    end endtask
    task recv(output [7:0] b); integer i; begin
        @(negedge tx); repeat (DIV + DIV/2) @(posedge clk);
        for (i = 0; i < 8; i = i + 1) begin b[i] = tx; repeat (DIV) @(posedge clk); end
    end endtask
    reg [7:0] r, h, l;
    reg signed [15:0] R [0:17];
    task readall; integer i; begin
        fork
            begin send("R"); send(0); send(18); end
            begin recv(r); for (i = 0; i < 18; i = i + 1) begin recv(h); recv(l); R[i] = {h, l}; end end
        join
    end endtask
    task wr1(input [4:0] a, input [15:0] v, output [7:0] ack); begin
        fork
            begin send("W"); send(a); send(1); send(v[15:8]); send(v[7:0]); end
            recv(ack);
        join
    end endtask
    task wr3(input [15:0] v3, input [15:0] v4, input [15:0] v5); begin
        fork
            begin send("W"); send(3); send(3); send(v3[15:8]); send(v3[7:0]); send(v4[15:8]); send(v4[7:0]);
                  send(v5[15:8]); send(v5[7:0]); end
            recv(r);
        join
    end endtask
    task scans(input integer n); begin repeat (n * SCAN + 10) @(posedge clk); end endtask
    task chk(input [255:0] what, input signed [15:0] got, input signed [15:0] want); begin
        if (got !== want) begin errors = errors + 1; $display("FAIL %0s: got %0d want %0d", what, got, want); end
        else $display("ok   %0s = %0d", what, got);
    end endtask

    reg [7:0] ack;
    initial begin
        repeat (50) @(posedge clk);
        readall;
        chk("magic", R[15], 16'sh4C44); chk("line RUN at boot", R[0], 1); chk("version 0", R[1], 0);
        // boot epoch, once
        wr1(10, 16'd77, ack); chk("epoch write ack W", ack, "W");
        wr1(10, 16'd78, ack); chk("second epoch write rejected", ack, "w");
        wr1(1, 16'd5, ack);   chk("version write rejected (C1)", ack, "w");
        scans(1); readall; chk("epoch", R[10], 77); chk("version untouched", R[1], 0); chk("rejected count", R[14], 2);
        // unconditional command on RUN
        wr3(1, 0, -1); scans(2); readall;
        chk("done", R[6], 1); chk("result executed RUN", R[7], 1); chk("conveyor", R[9], 1); chk("effects", R[8], 1);
        // pause via set_req -> version 1, conveyor stops
        wr1(2, 0, ack); scans(2); readall;
        chk("line PAUSED", R[0], 0); chk("version 1", R[1], 1); chk("conveyor stopped", R[9], 0); chk("set_req cleared", R[2], -1);
        // interlock on PAUSED -> refused 4
        wr3(2, 2, -1); scans(2); readall; chk("interlock refused", R[7], 4);
        // resume -> version 2
        wr1(2, 1, ack); scans(2); readall; chk("version 2", R[1], 2);
        // conditional with old version 1 (A-B-A) -> refused 3; interlock would execute
        wr1(11, 77, ack);
        wr3(3, 1, 1); scans(2); readall; chk("A-B-A conditional refused", R[7], 3);
        wr3(4, 2, -1); scans(2); readall; chk("A-B-A interlock executes", R[7], 1);
        // conditional with current version 2 and epoch 77 -> executed
        wr3(5, 1, 2); scans(2); readall; chk("conditional current executes", R[7], 1); chk("effect version", R[12], 2); chk("effect epoch", R[13], 77); chk("pauses applied", R[16], 1); chk("effect pause count", R[17], 1);
        // wrong epoch -> refused
        wr1(11, 76, ack); wr3(6, 1, 2); scans(2); readall; chk("conditional wrong epoch refused", R[7], 3);
        // pause and command in the same request window: both applied before one scan, pause first in program order
        wr1(11, 77, ack); wr1(2, 0, ack); wr3(7, 0, -1); scans(2); readall;
        chk("uncond. on PAUSED = stale", R[7], 2); chk("pauses applied 2", R[16], 2); chk("effect pause count 2", R[17], 2);
        wr1(16, 5, ack); chk("pause counter write rejected", ack, "w");
        // physical button: run then pause through the panel
        btn = 2'b10; repeat (1100000) @(posedge clk); btn = 0; scans(2); readall; chk("BTN1 -> RUN", R[0], 1);
        $display("errors=%0d", errors);
        $finish;
    end
endmodule
