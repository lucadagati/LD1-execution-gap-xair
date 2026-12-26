// Hardware cell controller for LD1 (XAIR): the semantics of LD1/docker/openplc/cell_ctl.st in logic.
//
// The scan runs every SCAN_CYC clock cycles (10 ms at 100 MHz by default, as the OpenPLC task) and executes the
// whole program of cell_ctl.st in ONE clock cycle, so check and effect cannot be interleaved with a change.
// Differences from the OpenPLC program, all on the side of the assumptions (C1) and (C4) of the paper:
//   * only the request registers (2 set_req, 3 cmd_seq, 4 cmd_mode, 5 cmd_expected, 11 cmd_expected_epoch) are
//     writable from the bus; the state (line_state, version, epoch, results, conveyor) is written by the scan alone,
//     so (C1) holds by construction and not by convention;
//   * register 10 (version epoch) can be written once after configuration, before the first state change: the host
//     writes a clock-derived boot epoch, so a restarted controller does not reuse old version values (C4);
//   * physical I/O: the conveyor and the line state drive LEDs and Pmod JA pins; BTN0 requests a pause and BTN1 a
//     run, as an operator panel wired to the controller would.
// Registers (16 bit, signed as INT in IEC 61131-3), same map as cell_ctl.st:
//   0 line_state 1 version 2 set_req 3 cmd_seq 4 cmd_mode 5 cmd_expected 6 cmd_done 7 cmd_result 8 effects
//   9 conveyor 10 version_epoch 11 cmd_expected_epoch   (extra, read-only) 12 version counter and 13 epoch in the
//   scan that executed the last command (ground truth of history violations, read with the result)
//   14 writes rejected (read-only register written from the bus) 15 magic 0x4C44 ("LD")
//   16 pauses applied (count of line-state changes to PAUSED, never read by the program) and 17 its value in the scan
//   that executed the last command: a ground truth of history violations independent of the version logic
// UART protocol, 8N1 at 100e6/DIV baud:
//   'R' start count            -> 'R' + count x 2 bytes (big endian)
//   'W' start count + 2*count   -> all writes applied in the same clock cycle, between scans;
//                                  reply 'W' if every register was writable, 'w' if some write was rejected
module plc_core #(parameter integer SCAN_CYC = 1_000_000) (
    input  wire        clk,
    // bus write: applied atomically (all registers of one request in one cycle) when wr_go is high
    input  wire        wr_go,
    input  wire [17:0] wr_mask,           // bit i: write register i
    input  wire [287:0] wr_data,          // register i in bits [16*i +: 16]
    output reg         wr_done = 0,
    output reg         wr_rejected = 0,
    // physical operator inputs (synchronized, active high)
    input  wire        btn_pause,
    input  wire        btn_run,
    output wire [287:0] regs_flat,
    output reg         scan_pulse = 0
);
    reg signed [15:0] line_state = 1, version = 0, set_req = -1, cmd_seq = 0, cmd_mode = 0, cmd_expected = -1,
                      cmd_done = 0, cmd_result = 0, effects = 0, conveyor = 0, version_epoch = 0,
                      cmd_expected_epoch = -1, eff_ver = 0, eff_epoch = 0, rejected = 0;
    reg [15:0] pauses = 0, eff_pauses = 0;
    reg epoch_locked = 0;
    reg [31:0] tick = 0;
    reg pend = 0;                          // a write waits one cycle if it coincides with a scan
    reg bp0 = 0, br0 = 0, bp_req = 0, br_req = 0;

    assign regs_flat = {eff_pauses, pauses, 16'h4C44, rejected, eff_epoch, eff_ver, cmd_expected_epoch, version_epoch, conveyor, effects,
                        cmd_result, cmd_done, cmd_expected, cmd_mode, cmd_seq, set_req, version, line_state};

    wire scan = (tick == SCAN_CYC - 1);
    // the version advance of cell_ctl.st, used by the scan
    wire signed [15:0] v_next = (version >= 16'sd32767) ? 16'sd0 : version + 16'sd1;
    wire signed [15:0] e_next = (version >= 16'sd32767) ? ((version_epoch >= 16'sd32767) ? 16'sd0 : version_epoch + 16'sd1)
                                                        : version_epoch;

    always @(posedge clk) begin
        wr_done <= 0;
        scan_pulse <= 0;
        tick <= scan ? 32'd0 : tick + 32'd1;
        // operator buttons: latch rising edges until the next scan
        bp0 <= btn_pause; br0 <= btn_run;
        if (btn_pause && !bp0) bp_req <= 1;
        if (btn_run && !br0) br_req <= 1;
        if (scan) begin
            // ---- one scan of cell_ctl.st ----
            scan_pulse <= 1;
            begin : prog
                reg signed [15:0] ls, sr, ver, ep, conv, eff, res, done;
                reg [15:0] pz;
                ls = line_state; sr = set_req; ver = version; ep = version_epoch; conv = conveyor; eff = effects;
                res = cmd_result; done = cmd_done; pz = pauses;
                if (sr < 0 && bp_req) sr = 0;            // panel pause, as an operator write of set_req
                else if (sr < 0 && br_req) sr = 1;
                if (sr >= 0) begin
                    if (sr != ls) begin
                        ls = sr; ver = v_next; ep = e_next;
                        if (sr == 0) pz = pz + 16'd1;
                    end
                    if (sr == 0) conv = 0;
                    sr = -1;
                end
                if (cmd_seq != done) begin
                    if (cmd_mode == 2 && ls != 1) res = 4;
                    else if (cmd_mode == 0 || cmd_mode == 2 ||
                             (cmd_mode == 1 && cmd_expected >= 0 && cmd_expected == ver && cmd_expected_epoch == ep)) begin
                        eff = eff + 1; conv = 1;
                        res = (ls == 1) ? 16'sd1 : 16'sd2;
                        eff_ver <= ver; eff_epoch <= ep; eff_pauses <= pz;   // version and pause count in the scan of the effect
                    end else res = 3;
                    done = cmd_seq;
                end
                if (ls != line_state) epoch_locked <= 1;
                line_state <= ls; set_req <= sr; version <= ver; version_epoch <= ep; conveyor <= conv;
                effects <= eff; cmd_result <= res; cmd_done <= done; pauses <= pz;
            end
            bp_req <= 0; br_req <= 0;
            if (wr_go) pend <= 1;
        end else if (wr_go || pend) begin
            pend <= 0;
            begin : wr
                reg rej;
                rej = 0;
                if (wr_mask[2])  set_req <= wr_data[16*2 +: 16];
                if (wr_mask[3])  cmd_seq <= wr_data[16*3 +: 16];
                if (wr_mask[4])  cmd_mode <= wr_data[16*4 +: 16];
                if (wr_mask[5])  cmd_expected <= wr_data[16*5 +: 16];
                if (wr_mask[11]) cmd_expected_epoch <= wr_data[16*11 +: 16];
                if (wr_mask[10]) begin
                    if (!epoch_locked) begin version_epoch <= wr_data[16*10 +: 16]; epoch_locked <= 1; end
                    else rej = 1;
                end
                if (wr_mask & 18'b11_1111_0011_1100_0011) rej = 1;   // 0,1,6,7,8,9,12..17 are written by the scan only
                if (rej) rejected <= rejected + 16'sd1;
                wr_rejected <= rej;
            end
            wr_done <= 1;
        end
    end
endmodule

module top #(parameter integer DIV = 100, parameter integer SCAN_CYC = 1_000_000) (
    input  wire       clk,
    input  wire [1:0] btn,
    output wire [3:0] led,
    input  wire       uart_rx,
    output wire       uart_tx,
    output wire [1:0] ja
);
    // ---- buttons: two-stage synchronizer + ~10 ms debounce ----
    reg [1:0] bs0 = 0, bs1 = 0, bdeb = 0; reg [19:0] bcnt = 0;
    always @(posedge clk) begin
        bs0 <= btn; bs1 <= bs0;
        if (bs1 == bdeb) bcnt <= 0;
        else begin bcnt <= bcnt + 1; if (&bcnt) bdeb <= bs1; end
    end

    reg wr_go = 0; reg [17:0] wr_mask = 0; reg [287:0] wr_data = 0;
    wire wr_done, wr_rej, scan_pulse;
    wire [287:0] regs;
    plc_core #(.SCAN_CYC(SCAN_CYC)) core (.clk(clk), .wr_go(wr_go), .wr_mask(wr_mask), .wr_data(wr_data),
        .wr_done(wr_done), .wr_rejected(wr_rej), .btn_pause(bdeb[0]), .btn_run(bdeb[1]), .regs_flat(regs),
        .scan_pulse(scan_pulse));

    // ---- physical outputs ----
    reg hb = 0; reg [7:0] hbc = 0;
    always @(posedge clk) if (scan_pulse) begin hbc <= hbc + 1; if (hbc == 49) begin hbc <= 0; hb <= ~hb; end end
    assign led = {hb, regs[16*7+1], regs[16*0], regs[16*9]};   // led0 conveyor, led1 RUN, led2 last result bit 1, led3 1 Hz
    assign ja  = {regs[16*0], regs[16*9]};                     // JA1 conveyor, JA2 line RUN

    // ---- UART RX ----
    reg [2:0] rxs = 3'b111;
    always @(posedge clk) rxs <= {rxs[1:0], uart_rx};
    wire rxd = rxs[2];
    reg [9:0] rx_cnt = 0; reg [3:0] rx_bit = 0; reg rx_busy = 0;
    reg [7:0] rx_sh = 0; reg [7:0] rx_data = 0; reg rx_valid = 0;
    always @(posedge clk) begin
        rx_valid <= 0;
        if (!rx_busy) begin
            if (!rxd) begin rx_busy <= 1; rx_cnt <= DIV/2; rx_bit <= 0; end
        end else if (rx_cnt != 0) rx_cnt <= rx_cnt - 1;
        else begin
            rx_cnt <= DIV - 1;
            if (rx_bit == 0) begin if (rxd) rx_busy <= 0; else rx_bit <= 1; end
            else if (rx_bit <= 8) begin rx_sh <= {rxd, rx_sh[7:1]}; rx_bit <= rx_bit + 1; end
            else begin rx_busy <= 0; if (rxd) begin rx_data <= rx_sh; rx_valid <= 1; end end
        end
    end

    // ---- UART TX ----
    reg [9:0] tx_cnt = 0; reg [3:0] tx_bit = 0; reg [9:0] tx_sh = 10'h3ff; reg tx_busy = 0;
    reg [7:0] tx_data = 0; reg tx_start = 0;
    assign uart_tx = tx_sh[0];
    always @(posedge clk) begin
        if (!tx_busy) begin
            if (tx_start) begin tx_sh <= {1'b1, tx_data, 1'b0}; tx_busy <= 1; tx_cnt <= DIV - 1; tx_bit <= 0; end
        end else if (tx_cnt != 0) tx_cnt <= tx_cnt - 1;
        else begin
            tx_cnt <= DIV - 1; tx_sh <= {1'b1, tx_sh[9:1]};
            if (tx_bit == 9) tx_busy <= 0; else tx_bit <= tx_bit + 1;
        end
    end

    // ---- protocol ----
    localparam S_CMD = 0, S_START = 1, S_COUNT = 2, S_DATA = 3, S_APPLY = 4, S_SEND = 5, S_WAITTX = 6;
    reg [2:0] st = S_CMD;
    reg [7:0] cmd = 0; reg [4:0] start = 0; reg [4:0] count = 0; reg [5:0] nbytes = 0; reg [5:0] bi = 0;
    reg [7:0] hi = 0;
    reg [7:0] obuf [0:36]; reg [5:0] olen = 0, optr = 0;
    reg [287:0] snap = 0;
    integer k;
    always @(posedge clk) begin
        tx_start <= 0;
        wr_go <= 0;
        case (st)
        S_CMD: if (rx_valid) begin
            cmd <= rx_data;
            if (rx_data == "R" || rx_data == "W") st <= S_START;
        end
        S_START: if (rx_valid) begin start <= rx_data[4:0]; st <= S_COUNT; end
        S_COUNT: if (rx_valid) begin
            count <= (rx_data > 18) ? 5'd18 : rx_data[4:0];
            if (cmd == "R") begin
                // snapshot of all registers in one cycle: values and versions read together
                snap <= regs; olen <= 1; optr <= 0; bi <= 0; obuf[0] <= "R"; st <= S_APPLY;
            end else begin
                wr_mask <= 0; bi <= 0; nbytes <= {rx_data[4:0], 1'b0}; st <= S_DATA;
                if (rx_data == 0) begin wr_go <= 1; st <= S_APPLY; end
            end
        end
        S_DATA: if (rx_valid) begin
            if (!bi[0]) hi <= rx_data;
            else begin
                wr_data[16*(start + bi[5:1]) +: 16] <= {hi, rx_data};
                wr_mask[start + bi[5:1]] <= 1'b1;
            end
            bi <= bi + 1;
            if (bi + 1 == nbytes) begin wr_go <= 1; st <= S_APPLY; end
        end
        S_APPLY: begin
            if (cmd == "R") begin
                // serialize count registers from the snapshot
                if (bi[4:0] == count) begin olen <= {count, 1'b0} + 1; optr <= 0; st <= S_SEND; end
                else begin
                    obuf[{bi[4:0], 1'b0} + 1] <= snap[16*(start + bi[4:0]) + 8 +: 8];
                    obuf[{bi[4:0], 1'b0} + 2] <= snap[16*(start + bi[4:0]) +: 8];
                    bi <= bi + 1;
                end
            end else if (wr_done) begin
                obuf[0] <= wr_rej ? "w" : "W"; olen <= 1; optr <= 0; st <= S_SEND;
            end
        end
        S_SEND: if (optr == olen) st <= S_CMD;
                else if (!tx_busy && !tx_start) begin tx_data <= obuf[optr]; tx_start <= 1; optr <= optr + 1; st <= S_WAITTX; end
        S_WAITTX: if (tx_busy) st <= S_SEND;
        endcase
    end
endmodule
