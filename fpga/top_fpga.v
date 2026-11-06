// top_fpga.v - Nexys A7 top level for the Tomasulo RV32IM core (board-independent logic; pins are in nexys_a7.xdc)
//
//   * CPU_RESETN (red button, active low): asserted asynchronously, released synchronously. The core also stays in
//     reset for 3 clocks after configuration.
//   * The program runs from the block RAM that IMEM_FILE / DMEM_FILE initialise (add the .hex files to the Vivado
//     project as sources, or use absolute paths with forward slashes).
//   * When the program ends (the core halts on the all-zero word after main returns) the top level latches
//        a0 (the last value committed to x10), the cycle count and the instruction count
//     and sends them over the USB-UART (115200 baud, 8N1):   A0=2F996487 CYC=00001336 INS=00000A9B BR=00000000 FLU=00000000 CPI=1.426 IPC=0.701<CR><LF>
//     (A0..FLU in hex, like the LEDs and the 7-segment display; BR = branches retired, FLU = flushes = mispredicted branches;
//      CPI = cycles / instructions and IPC = instructions / cycles, decimal with 3 digits, computed on the board after the halt)
//     The line is sent again every REPEAT_CYCLES clocks (0 = once only), so a terminal opened late still shows it.
//   * LEDs, default (SW[5:2] = 0000): while running, a binary counter; after the halt, the value chosen by SW[1:0]:
//        00 a0[15:0]   01 a0[31:16]   10 cycles[15:0]   11 instructions[15:0]
//   * LIVE view (SW[2] = 1): the LEDs follow the running core, chosen by SW[1:0]:
//        00 cycles since the start of this run [15:0]    01 instructions since the start of this run [15:0]
//        10 status word    11 last value written to a register [15:0]
//        The core restarts the program by itself after the halt, so the live counters restart from 0 with every run
//        (no reset needed). The result view and the UART line keep the numbers of the FIRST halt.
//        status word: 15 halted | 14 flush (mispredicted branch) | 13 a branch retires now | 12 ...and it was taken (0 = not taken)
//                     | 11 an instruction retires now | 10 it writes a register | 9 last branch was taken | 4:0 register number written
//   * SLOW MOTION (SW[4:3]): 00 full speed | 01 about 190 steps/s | 10 about 6 steps/s | 11 about 1.5 steps/s  (one step = one core clock cycle)
//     SW[5] = 1 pauses the core. Changing the switches while the program runs is allowed. (In the live view nothing is lost
//     by pressing CPU RESET: the program restarts at the chosen speed.)
//
//   * LIVE TRACE over the UART (parameter TRACE_EN = 1): while the slow-motion switches are not 00 (SW[4:3] = 01, 10 or 11), the
//     summary line is replaced by ONE LINE PER RETIRED INSTRUCTION, as it happens on the board (use 10 = about 6 per second):
//        C=000012 I=00000B REG x10 <= 000001AD                prev=N      register write: which register, which value
//        C=000013 I=00000C BRANCH taken, pred. OK             prev=T      conditional branch: taken or not, predicted right or not
//        C=000014 I=00000D BRANCH not-taken, MISPRED!         prev=T      ... MISPRED! = wrong prediction: the core flushes
//        C=000015 I=00000E STORE retires (memory write)       prev=N
//        C=000016 I=00000F -- program ended, restarting --    prev=N      the core restarts the program by itself
//     C = cycle of this run, I = number of the retired instruction in this run (hex), prev = outcome of the branch BEFORE this
//     line (T taken, N not taken). The same events are on the LEDs (SW[2]=1, SW[1:0]=10, the status word). With SW[4:3] = 00 the
//     summary line (A0= CYC= INS= BR= FLU= CPI= IPC=) is sent as before. Not shown: the PC, the instruction text and the RAT
//     (the core does not export them; the core is unchanged).
//
//   The core runs on a clock made by clk_gen.v (MMCM): 100 MHz * CORE_MULT / CORE_DIV, default 50 MHz. CLK_HZ must be
//   that frequency (it sets the UART baud divider). If Vivado reports negative slack, lower the clock (clk_gen.v lists the settings).
module top_fpga #(
    parameter CORE_MULT     = 8,                // core clock = 100 MHz * CORE_MULT / CORE_DIV (see clk_gen.v)
    parameter CORE_DIV      = 16,
    parameter CLK_HZ        = 50_000_000,       // MUST equal 100e6 * CORE_MULT / CORE_DIV (sets the UART baud divider)
    parameter BAUD          = 115200,
    parameter IMEM_FILE     = "imem.hex",
    parameter DMEM_FILE     = "dmem.hex",
    parameter PRED_MODE     = 3,
    parameter OPT           = 31,               // speed options (rtl/core.v). 31 = the verified single-issue core; 127 = 31 + dual-issue phase 1 (second result-bus lane + two-wide commit)
    parameter REPEAT_CYCLES = 50_000_000,       // clocks between two result lines (1 s at 50 MHz); 0 = send once
    parameter TRACE_EN      = 1,                // 1: live trace over the UART in slow motion (see above); 0: only the summary line
    parameter N1 = 18, parameter N2 = 23, parameter N3 = 25,  // slow motion: one core clock every 2**N clocks (simulation overrides these)
    parameter SCAN_BITS = 19                    // 7-segment scan counter width (simulation overrides it)
) (
    input  wire        CLK100MHZ,
    input  wire        CPU_RESETN,
    input  wire [5:0]  SW,
    output wire        UART_RXD_OUT,            // FPGA -> PC (named from the USB-UART chip's side in Digilent's files)
    output wire [15:0] LED,
    output wire [6:0]  SEG,                 // 7-segment display: segments CG..CA (active low)
    output wire [7:0]  AN,                  // 7-segment display: digit enables AN7..AN0 (active low)
    output wire        DP
);
    // ---- core clock from the MMCM ----
    wire clk, locked;
    clk_gen #(.MULT(CORE_MULT), .DIV0(CORE_DIV)) u_clk (.clk_in(CLK100MHZ), .clk_out(clk), .locked(locked));

    // ---- reset: async assert (button or clock not locked), sync release ----
    wire rst_in_n = CPU_RESETN & locked;
    reg [2:0] rst_sync = 3'b000;
    always @(posedge clk or negedge rst_in_n) begin
        if (!rst_in_n) rst_sync <= 3'b000;
        else           rst_sync <= {rst_sync[1:0], 1'b1};
    end
    wire reset_n = rst_sync[2];

    // ---- switches: 2-flop synchroniser ----
    reg [5:0] sw_a = 6'b0, sw_b = 6'b0;
    always @(posedge clk) begin sw_a <= SW; sw_b <= sw_a; end

    // ---- slow motion / pause: the core gets the clock only in the cycles where core_ce = 1 ----
    reg [24:0] rate_cnt = 25'd0;
    always @(posedge clk) rate_cnt <= rate_cnt + 25'd1;
    reg pulse;
    always @(*) begin
        case (sw_b[4:3])
            2'd0:    pulse = 1'b1;
            2'd1:    pulse = &rate_cnt[N1-1:0];
            2'd2:    pulse = &rate_cnt[N2-1:0];
            default: pulse = &rate_cnt[N3-1:0];
        endcase
    end
    reg core_ce = 1'b0;
    always @(posedge clk) core_ce <= pulse & ~sw_b[5];
    wire core_clk;
    clk_gate u_gate (.clk(clk), .ce(core_ce), .gclk(core_clk));

    // ---- the core ----
    wire        core_halt, dbg_commit_valid, dbg_flush, dbg_rf_we, dbg_br_commit, dbg_br_taken;
    wire        dbg_commit_valid2, dbg_rf_we2;                 // second retire slot (OPT bit 6; always 0 otherwise)
    wire [4:0]  dbg_commit_rd, dbg_commit_rd2;
    wire [31:0] dbg_commit_data, dbg_commit_data2, cycle_count, instr_count;

    core #(.IMEM_FILE(IMEM_FILE), .DMEM_FILE(DMEM_FILE), .PRED_MODE(PRED_MODE), .OPT(OPT)) u_core (
        .clk(core_clk), .reset_n(reset_n), .core_halt(core_halt),
        .dbg_commit_valid(dbg_commit_valid), .dbg_commit_rd(dbg_commit_rd),
        .dbg_commit_data(dbg_commit_data), .dbg_flush(dbg_flush), .dbg_rf_we(dbg_rf_we),
        .dbg_br_commit(dbg_br_commit), .dbg_br_taken(dbg_br_taken),
        .cycle_count(cycle_count), .instr_count(instr_count));
    // single-issue core (OPT < 64): there is no second retire slot, so its signals are constant 0 here
    assign dbg_commit_valid2 = 1'b0;
    assign dbg_rf_we2        = 1'b0;
    assign dbg_commit_rd2    = 5'd0;
    assign dbg_commit_data2  = 32'd0;

    // ---- LIVE counters: cycles and instructions since the start of the current run. The core restarts the program by itself
    //      one clock after the halt, so these restart from 0 with every run: the live view always has something moving. ----
    reg [31:0] live_cyc, live_ins;
    always @(posedge core_clk or negedge reset_n) begin
        if (!reset_n)        begin live_cyc <= 32'd0; live_ins <= 32'd0; end
        else if (core_halt)  begin live_cyc <= 32'd0; live_ins <= 32'd0; end
        else begin
            live_cyc <= live_cyc + 32'd1;
            live_ins <= live_ins + {31'd0, dbg_commit_valid} + {31'd0, dbg_commit_valid2};   // one or two retire per cycle
        end
    end

    // ---- a0 = the last value written to x10 ----
    reg [31:0] a0;
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)                                  a0 <= 32'd0;
        else begin
            if (dbg_rf_we  && dbg_commit_rd  == 5'd10) a0 <= dbg_commit_data;
            if (dbg_rf_we2 && dbg_commit_rd2 == 5'd10) a0 <= dbg_commit_data2;     // second slot = the younger instruction: it wins
        end
    end

    // ---- branch statistics since the start of the run: retired branches and flushes (= mispredicted branches).
    //      Same style as the live counters above; they are frozen into br_f / fl_f at the first halt and sent over the UART. ----
    reg [31:0] br_cnt, fl_cnt;
    always @(posedge core_clk or negedge reset_n) begin
        if (!reset_n)        begin br_cnt <= 32'd0; fl_cnt <= 32'd0; end
        else if (core_halt)  begin br_cnt <= 32'd0; fl_cnt <= 32'd0; end
        else begin
            br_cnt <= br_cnt + {31'd0, dbg_br_commit};
            fl_cnt <= fl_cnt + {31'd0, dbg_flush};
        end
    end

    // ---- result report ----
    localparam MSG_LEN = 84;    // "A0=" 8 " CYC=" 8 " INS=" 8 " BR=" 8 " FLU=" 8 " CPI=" d.ddd " IPC=" d.ddd CR LF
    reg        halted;
    reg [31:0] a0_f, cyc_f, ins_f, br_f, fl_f;      // values frozen at the halt
    reg [15:0] cpi_bcd, ipc_bcd;                    // CPI and IPC x 1000, as 4 decimal digits (d.ddd), computed after the halt
    reg        sending, start_send;
    reg [6:0]  idx;
    reg [31:0] rep_cnt;

    function [7:0] hexc(input [3:0] n);
        hexc = (n < 4'd10) ? (8'h30 + {4'd0, n}) : (8'h41 + {4'd0, n} - 8'd10);
    endfunction
    function [7:0] decc(input [3:0] n);
        decc = 8'h30 + {4'd0, n};
    endfunction

    function [7:0] msg_byte(input [6:0] i, input [31:0] a, input [31:0] c, input [31:0] n, input [31:0] b, input [31:0] f,
                            input [15:0] cpi, input [15:0] ipc);
        begin
            if      (i >= 7'd3  && i <= 7'd10) msg_byte = hexc(a >> ((7'd10 - i) * 4));
            else if (i >= 7'd16 && i <= 7'd23) msg_byte = hexc(c >> ((7'd23 - i) * 4));
            else if (i >= 7'd29 && i <= 7'd36) msg_byte = hexc(n >> ((7'd36 - i) * 4));
            else if (i >= 7'd41 && i <= 7'd48) msg_byte = hexc(b >> ((7'd48 - i) * 4));
            else if (i >= 7'd54 && i <= 7'd61) msg_byte = hexc(f >> ((7'd61 - i) * 4));
            else case (i)
                7'd0:  msg_byte = "A";   7'd1:  msg_byte = "0";   7'd2:  msg_byte = "=";
                7'd11: msg_byte = " ";   7'd12: msg_byte = "C";   7'd13: msg_byte = "Y";   7'd14: msg_byte = "C";   7'd15: msg_byte = "=";
                7'd24: msg_byte = " ";   7'd25: msg_byte = "I";   7'd26: msg_byte = "N";   7'd27: msg_byte = "S";   7'd28: msg_byte = "=";
                7'd37: msg_byte = " ";   7'd38: msg_byte = "B";   7'd39: msg_byte = "R";   7'd40: msg_byte = "=";
                7'd49: msg_byte = " ";   7'd50: msg_byte = "F";   7'd51: msg_byte = "L";   7'd52: msg_byte = "U";   7'd53: msg_byte = "=";
                7'd62: msg_byte = " ";   7'd63: msg_byte = "C";   7'd64: msg_byte = "P";   7'd65: msg_byte = "I";   7'd66: msg_byte = "=";
                7'd67: msg_byte = decc(cpi[15:12]);  7'd68: msg_byte = ".";
                7'd69: msg_byte = decc(cpi[11:8]);   7'd70: msg_byte = decc(cpi[7:4]);   7'd71: msg_byte = decc(cpi[3:0]);
                7'd72: msg_byte = " ";   7'd73: msg_byte = "I";   7'd74: msg_byte = "P";   7'd75: msg_byte = "C";   7'd76: msg_byte = "=";
                7'd77: msg_byte = decc(ipc[15:12]);  7'd78: msg_byte = ".";
                7'd79: msg_byte = decc(ipc[11:8]);   7'd80: msg_byte = decc(ipc[7:4]);   7'd81: msg_byte = decc(ipc[3:0]);
                7'd82: msg_byte = 8'h0D;
                default: msg_byte = 8'h0A;          // 83
            endcase
        end
    endfunction

    // ---- trace line (55 bytes): "C=cccccc I=iiiiii <28 characters of event text> prev=T" CR LF ----
    localparam [28*8-1:0] TX_BT = "BRANCH taken, pred. OK      ";   // each text is exactly 28 characters
    localparam [28*8-1:0] TX_BM = "BRANCH taken, MISPRED!      ";
    localparam [28*8-1:0] TX_NT = "BRANCH not-taken, pred. OK  ";
    localparam [28*8-1:0] TX_NM = "BRANCH not-taken, MISPRED!  ";
    localparam [28*8-1:0] TX_ST = "STORE retires (memory write)";
    localparam [28*8-1:0] TX_HL = "-- program ended, restarting";
    localparam TLEN = 55;
    function [7:0] tbyte(input [5:0] i, input [1:0] kind, input tk, input fl, input pv, input [4:0] rd,
                         input [31:0] d, input [23:0] cy, input [23:0] ins);
        reg [28*8-1:0] s;
        reg [5:0]      j;
        reg [3:0]      tens;
        reg [7:0]      ones;
        begin
            j    = i - 6'd18;
            tens = (rd >= 5'd30) ? 4'd3 : (rd >= 5'd20) ? 4'd2 : (rd >= 5'd10) ? 4'd1 : 4'd0;
            ones = {3'd0, rd} - ({4'd0, tens} * 8'd10);
            case (kind)
                2'd0:    s = TX_HL;
                2'd2:    s = tk ? (fl ? TX_BM : TX_BT) : (fl ? TX_NM : TX_NT);
                default: s = TX_ST;
            endcase
            if      (i >= 6'd2  && i <= 6'd7)  tbyte = hexc(cy  >> ((6'd7  - i) * 4));
            else if (i >= 6'd11 && i <= 6'd16) tbyte = hexc(ins >> ((6'd16 - i) * 4));
            else if (i >= 6'd18 && i <= 6'd45) begin
                if (kind == 2'd1) begin                                   // register write: "REG x10 <= 000001AD" + spaces
                    if      (j == 6'd0)  tbyte = "R";
                    else if (j == 6'd1)  tbyte = "E";
                    else if (j == 6'd2)  tbyte = "G";
                    else if (j == 6'd4)  tbyte = "x";
                    else if (j == 6'd5)  tbyte = decc(tens);
                    else if (j == 6'd6)  tbyte = decc(ones[3:0]);
                    else if (j == 6'd8)  tbyte = "<";
                    else if (j == 6'd9)  tbyte = "=";
                    else if (j >= 6'd11 && j <= 6'd18) tbyte = hexc(d >> ((6'd18 - j) * 4));
                    else                 tbyte = " ";
                end else tbyte = s[8 * (6'd27 - j) +: 8];
            end else case (i)
                6'd0:  tbyte = "C";   6'd1:  tbyte = "=";   6'd8:  tbyte = " ";   6'd9:  tbyte = "I";   6'd10: tbyte = "=";
                6'd17: tbyte = " ";   6'd46: tbyte = " ";   6'd47: tbyte = "p";   6'd48: tbyte = "r";   6'd49: tbyte = "e";
                6'd50: tbyte = "v";   6'd51: tbyte = "=";   6'd52: tbyte = pv ? "T" : "N";
                6'd53: tbyte = 8'h0D;
                default: tbyte = 8'h0A;                                    // 54
            endcase
        end
    endfunction

    wire       tx_ready;
    wire       trace_mode = (TRACE_EN != 0) && (sw_b[4:3] != 2'b00);         // slow motion: trace lines instead of the summary
    reg        tsending;                                                      // a trace line is going out
    wire       tx_valid = (sending | tsending) & tx_ready;                    // the summary line has priority (it is only started when no trace line is going out)
    reg  [5:0] tidx;
    reg  [1:0] t_kind;  reg t_taken, t_flush, t_prev;  reg [4:0] t_rd;  reg [31:0] t_data;  reg [23:0] t_cyc, t_ins;
    wire [7:0] tx_byte  = sending ? msg_byte(idx, a0_f, cyc_f, ins_f, br_f, fl_f, cpi_bcd, ipc_bcd)
                                  : tbyte(tidx, t_kind, t_taken, t_flush, t_prev, t_rd, t_data, t_cyc, t_ins);

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_uart (
        .clk(clk), .reset_n(reset_n), .data(tx_byte), .valid(tx_valid), .ready(tx_ready), .tx(UART_RXD_OUT));

    // ---- CPI and IPC (x 1000, rounded) after the halt: CPI = cycles / instructions, IPC = instructions / cycles.
    //      A small bit-serial divider and a binary-to-decimal converter, used one after the other (about 200 clocks in all). ----
    reg        go_d;                                // one clock after the halt latch: the frozen values are valid
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) go_d <= 1'b0;
        else          go_d <= core_halt && !halted;
    end
    wire [41:0] cyc_x1000 = ({10'd0, cyc_f} << 10) - ({10'd0, cyc_f} << 4) - ({10'd0, cyc_f} << 3);   // cycles * 1000
    wire [41:0] ins_x1000 = ({10'd0, ins_f} << 10) - ({10'd0, ins_f} << 4) - ({10'd0, ins_f} << 3);
    wire [41:0] cpi_num   = cyc_x1000 + {11'd0, ins_f[31:1]};     // + half the divisor: rounds to nearest
    wire [41:0] ipc_num   = ins_x1000 + {11'd0, cyc_f[31:1]};
    reg  [3:0]  st;
    localparam ST_IDLE = 4'd0, ST_CPI = 4'd1, ST_CPI_W = 4'd2, ST_IPC = 4'd3, ST_IPC_W = 4'd4, ST_B1 = 4'd5, ST_B1_W = 4'd6, ST_B2 = 4'd7, ST_B2_W = 4'd8;
    reg  [13:0] cpi_q, ipc_q;
    wire        use_cpi   = (st == ST_CPI) || (st == ST_CPI_W);
    wire        div_start = (st == ST_CPI) || (st == ST_IPC);
    wire [41:0] div_quo;
    wire        div_done;
    div42 u_div (.clk(clk), .reset_n(reset_n), .start(div_start),
                 .num(use_cpi ? cpi_num : ipc_num), .den(use_cpi ? ins_f : cyc_f), .quo(div_quo), .done(div_done));
    wire        bcd_start = (st == ST_B1) || (st == ST_B2);
    wire [39:0] bcd_out;
    wire        bcd_done;
    bin2bcd u_bcd (.clk(clk), .reset_n(reset_n), .start(bcd_start), .bin((st == ST_B1 || st == ST_B1_W) ? {18'd0, cpi_q} : {18'd0, ipc_q}),
                   .bcd(bcd_out), .done(bcd_done));
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin st <= ST_IDLE; cpi_q <= 14'd0; ipc_q <= 14'd0; cpi_bcd <= 16'd0; ipc_bcd <= 16'd0; start_send <= 1'b0; end
        else begin
            start_send <= 1'b0;
            case (st)
                ST_IDLE:  if (go_d) st <= ST_CPI;
                ST_CPI:   st <= ST_CPI_W;
                ST_CPI_W: if (div_done) begin cpi_q <= (div_quo > 42'd9999) ? 14'd9999 : div_quo[13:0]; st <= ST_IPC; end
                ST_IPC:   st <= ST_IPC_W;
                ST_IPC_W: if (div_done) begin ipc_q <= (div_quo > 42'd9999) ? 14'd9999 : div_quo[13:0]; st <= ST_B1; end
                ST_B1:    st <= ST_B1_W;
                ST_B1_W:  if (bcd_done) begin cpi_bcd <= bcd_out[15:0]; st <= ST_B2; end
                ST_B2:    st <= ST_B2_W;
                ST_B2_W:  if (bcd_done) begin ipc_bcd <= bcd_out[15:0]; start_send <= 1'b1; st <= ST_IDLE; end
                default:  st <= ST_IDLE;
            endcase
        end
    end

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            halted <= 1'b0; sending <= 1'b0; idx <= 7'd0; rep_cnt <= 32'd0;
            a0_f <= 32'd0; cyc_f <= 32'd0; ins_f <= 32'd0; br_f <= 32'd0; fl_f <= 32'd0;
        end else if (core_halt && !halted) begin
            halted <= 1'b1;
            a0_f   <= a0;
            cyc_f  <= cycle_count;
            ins_f  <= instr_count;
            br_f   <= br_cnt;
            fl_f   <= fl_cnt;
            sending <= 1'b0;
            idx     <= 7'd0;
        end else if (start_send && !trace_mode && !tsending) begin
            sending <= 1'b1;                        // CPI / IPC are ready: the first line goes out (not in trace mode: trace lines instead)
            idx     <= 7'd0;
            rep_cnt <= 32'd0;
        end else if (sending) begin
            if (tx_ready) begin
                if (idx == MSG_LEN - 1) begin sending <= 1'b0; idx <= 7'd0; rep_cnt <= 32'd0; end
                else                          idx <= idx + 7'd1;
            end
        end else if (halted && st == ST_IDLE && REPEAT_CYCLES != 0 && !trace_mode && !tsending) begin
            if (rep_cnt == REPEAT_CYCLES - 1) begin sending <= 1'b1; idx <= 7'd0; end
            else                                    rep_cnt <= rep_cnt + 32'd1;
        end
    end

    // ---- live bookkeeping (clk domain; the core's outputs are stable for the whole core cycle) ----
    reg [31:0] lastv;                               // last value written to a register
    reg        last_br_taken;                       // outcome of the last retired branch
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin lastv <= 32'd0; last_br_taken <= 1'b0; end
        else begin
            if (dbg_rf_we)     lastv <= dbg_commit_data;
            if (dbg_rf_we2)    lastv <= dbg_commit_data2;                          // the younger one of the two
            if (dbg_br_commit) last_br_taken <= dbg_br_taken;
        end
    end

    // ---- LIVE TRACE: one record per core step in which an instruction retires (or the program ends). The record is taken in the
    //      core-clock domain (same style as the live counters), handed over to the UART logic with a toggle bit, and sent as one line. ----
    reg        prev_br;                             // outcome of the last retired branch, BEFORE the current record
    reg        ev_tgl;
    reg [1:0]  ev_kind;                             // 0 program ended | 1 register write | 2 conditional branch | 3 store / other
    reg        ev_taken, ev_flush, ev_prev;
    reg [4:0]  ev_rd;
    reg [31:0] ev_data;
    reg [23:0] ev_cyc, ev_ins;
    always @(posedge core_clk or negedge reset_n) begin
        if (!reset_n) begin
            prev_br <= 1'b0; ev_tgl <= 1'b0; ev_kind <= 2'd3; ev_taken <= 1'b0; ev_flush <= 1'b0; ev_prev <= 1'b0;
            ev_rd <= 5'd0; ev_data <= 32'd0; ev_cyc <= 24'd0; ev_ins <= 24'd0;
        end else begin
            if (dbg_br_commit && !core_halt) prev_br <= dbg_br_taken;
            if (core_halt || dbg_commit_valid || dbg_commit_valid2 || dbg_flush) begin
                ev_tgl   <= ~ev_tgl;
                ev_kind  <= core_halt ? 2'd0 : dbg_br_commit ? 2'd2 : (dbg_rf_we | dbg_rf_we2) ? 2'd1 : 2'd3;
                ev_taken <= dbg_br_taken;
                ev_flush <= dbg_flush;
                ev_prev  <= prev_br;
                ev_rd    <= dbg_rf_we2 ? dbg_commit_rd2 : dbg_commit_rd;
                ev_data  <= dbg_rf_we2 ? dbg_commit_data2 : dbg_commit_data;
                ev_cyc   <= live_cyc[23:0];
                ev_ins   <= live_ins[23:0] + {23'd0, (dbg_commit_valid | dbg_commit_valid2) & ~core_halt};   // number of this instruction
            end
        end
    end

    reg ev_a, ev_b, ev_c;                           // synchroniser for the toggle, then edge detect
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin ev_a <= 1'b0; ev_b <= 1'b0; ev_c <= 1'b0; end
        else          begin ev_a <= ev_tgl; ev_b <= ev_a; ev_c <= ev_b; end
    end
    wire ev_new = (ev_b != ev_c);

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            tsending <= 1'b0; tidx <= 6'd0;
            t_kind <= 2'd3; t_taken <= 1'b0; t_flush <= 1'b0; t_prev <= 1'b0; t_rd <= 5'd0; t_data <= 32'd0; t_cyc <= 24'd0; t_ins <= 24'd0;
        end else if (tsending) begin
            if (tx_ready && !sending) begin         // this clock the UART takes byte tidx
                if (tidx == TLEN - 1) begin tsending <= 1'b0; tidx <= 6'd0; end
                else                        tidx <= tidx + 6'd1;
            end
        end else if (ev_new && trace_mode && !sending) begin
            tsending <= 1'b1; tidx <= 6'd0;
            t_kind <= ev_kind; t_taken <= ev_taken; t_flush <= ev_flush; t_prev <= ev_prev; t_rd <= ev_rd;
            t_data <= ev_data; t_cyc <= ev_cyc; t_ins <= ev_ins;
        end
    end

    // ---- LEDs ----
    wire [15:0] status = {halted, dbg_flush, dbg_br_commit, dbg_br_commit & dbg_br_taken, dbg_commit_valid | dbg_commit_valid2, dbg_rf_we | dbg_rf_we2,
                          last_br_taken, 4'b0000, (dbg_rf_we2 ? dbg_commit_rd2 : dbg_rf_we ? dbg_commit_rd : 5'd0)};
    reg [15:0] view, live_view;
    always @(*) begin
        case (sw_b[1:0])
            2'd0:    begin view = a0_f[15:0];  live_view = live_cyc[15:0]; end
            2'd1:    begin view = a0_f[31:16]; live_view = live_ins[15:0]; end
            2'd2:    begin view = cyc_f[15:0]; live_view = status; end
            default: begin view = ins_f[15:0]; live_view = lastv[15:0]; end
        endcase
    end
    assign LED = sw_b[2] ? live_view : (halted ? view : cycle_count[25:10]);

    // ---- 7-segment display: the same choice as the LEDs, but all 32 bits as 8 hex digits ----
    reg [31:0] disp;
    always @(*) begin
        if (sw_b[2]) begin                           // LIVE view
            case (sw_b[1:0])
                2'd0:    disp = live_cyc;
                2'd1:    disp = live_ins;
                2'd2:    disp = {16'h0000, status};
                default: disp = lastv;
            endcase
        end else begin                               // result view (before the halt: the running cycle counter)
            case (sw_b[1:0])
                2'd0, 2'd1: disp = halted ? a0_f : cycle_count;
                2'd2:       disp = halted ? cyc_f : cycle_count;
                default:    disp = halted ? ins_f : instr_count;
            endcase
        end
    end
    seven_seg #(.SCAN_BITS(SCAN_BITS)) u_seg (.clk(clk), .reset_n(reset_n), .value(disp), .SEG(SEG), .AN(AN), .DP(DP));
endmodule


// ---- bit-serial restoring divider: quo = num / den (42 clocks); den = 0 gives quo = 0 ----
module div42 (input wire clk, input wire reset_n, input wire start, input wire [41:0] num, input wire [31:0] den,
              output reg [41:0] quo, output reg done);
    reg [41:0] n;
    reg [32:0] r;
    reg [6:0]  cnt;
    reg        busy;
    wire [32:0] r_sh = {r[31:0], n[41]};
    wire        ge   = (den != 32'd0) && (r_sh >= {1'b0, den});
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin busy <= 1'b0; done <= 1'b0; quo <= 42'd0; r <= 33'd0; n <= 42'd0; cnt <= 7'd0; end
        else begin
            done <= 1'b0;
            if (start) begin n <= num; r <= 33'd0; quo <= 42'd0; cnt <= 7'd0; busy <= 1'b1; end
            else if (busy) begin
                r   <= ge ? (r_sh - {1'b0, den}) : r_sh;
                quo <= {quo[40:0], ge};
                n   <= {n[40:0], 1'b0};
                cnt <= cnt + 7'd1;
                if (cnt == 7'd41) begin busy <= 1'b0; done <= 1'b1; end
            end
        end
    end
endmodule

// ---- binary to decimal (double dabble), 32 clocks: bcd = 10 decimal digits of bin ----
module bin2bcd (input wire clk, input wire reset_n, input wire start, input wire [31:0] bin,
                output reg [39:0] bcd, output reg done);
    reg [31:0] sh;
    reg [5:0]  cnt;
    reg        busy;
    reg [39:0] adj;
    integer k;
    always @(*) begin
        adj = bcd;
        for (k = 0; k < 10; k = k + 1)
            if (bcd[4*k +: 4] >= 4'd5) adj[4*k +: 4] = bcd[4*k +: 4] + 4'd3;
    end
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin busy <= 1'b0; done <= 1'b0; bcd <= 40'd0; sh <= 32'd0; cnt <= 6'd0; end
        else begin
            done <= 1'b0;
            if (start) begin sh <= bin; bcd <= 40'd0; cnt <= 6'd0; busy <= 1'b1; end
            else if (busy) begin
                {bcd, sh} <= {adj, sh} << 1;
                cnt <= cnt + 6'd1;
                if (cnt == 6'd31) begin busy <= 1'b0; done <= 1'b1; end
            end
        end
    end
endmodule