// tb_decoder.v - self-checking testbench for decoder.v
// run (opcode.vh must be in this folder):  iverilog -g2005 -I. -o sim tb_decoder.v decoder.v && vvp sim
//
// How it checks:
//   1. real instructions with known encodings (hand-checked against the RISC-V manual)
//   2. instructions BUILT by encoder functions from random fields; the decoder must give the
//      same register numbers and immediates back (independent of any decode formula)
//   3. every opcode x funct3 x funct7 combination (exercises "illegal" and every class)
//   4. 60k random words
// The rules the decoder must follow are written once, in function cls() and task verify().
`timescale 1ns/1ps
module tb_decoder;
    reg  [31:0] instr = 0;
    wire [4:0]  rs1, rs2, rd, op;
    wire [2:0]  fu_class;
    wire        uses_rs1, uses_rs2, use_imm, has_rd, is_branch, is_jal, is_jalr, illegal;
    wire [31:0] imm;

    decoder dut (.instr(instr), .rs1(rs1), .rs2(rs2), .rd(rd), .uses_rs1(uses_rs1), .uses_rs2(uses_rs2),
                 .use_imm(use_imm), .has_rd(has_rd), .imm(imm), .fu_class(fu_class), .op(op),
                 .is_branch(is_branch), .is_jal(is_jal), .is_jalr(is_jalr), .illegal(illegal));

    // fu_class numbers (must equal the FU_* block in opcode.vh)
    localparam [2:0] F_ALU = 0, F_MUL = 1, F_DIV = 2, F_LOAD = 3, F_STORE = 4, F_BRANCH = 5, F_JUMP = 6;
    // instruction classes used by this testbench
    localparam C_ILL = 0, C_LUI = 1, C_JAL = 2, C_JALR = 3, C_BR = 4, C_LD = 5, C_ST = 6,
               C_ADDI = 7, C_SLLI = 8, C_SRLI = 9, C_SRAI = 10, C_R = 11, C_RALT = 12, C_MUL = 13, C_DIV = 14;

    integer errors = 0, checks = 0;
    task chk(input cond, input [8*40-1:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1;
                if (errors <= 30) $display("FAIL %0s  instr=%h (t=%0t)", name, instr, $time); end end
    endtask

    // ---------------- encoders (straight from the manual's bit layouts) ----------------
    function [31:0] enc_r(input [6:0] f7, input [4:0] r2, input [4:0] r1, input [2:0] f3, input [4:0] r0, input [6:0] o);
        enc_r = {f7, r2, r1, f3, r0, o};
    endfunction
    function [31:0] enc_i(input [11:0] im, input [4:0] r1, input [2:0] f3, input [4:0] r0, input [6:0] o);
        enc_i = {im, r1, f3, r0, o};
    endfunction
    function [31:0] enc_s(input [11:0] im, input [4:0] r2, input [4:0] r1, input [2:0] f3, input [6:0] o);
        enc_s = {im[11:5], r2, r1, f3, im[4:0], o};
    endfunction
    function [31:0] enc_b(input [12:0] im, input [4:0] r2, input [4:0] r1, input [2:0] f3, input [6:0] o);
        enc_b = {im[12], im[10:5], r2, r1, f3, im[4:1], im[11], o};
    endfunction
    function [31:0] enc_u(input [19:0] im, input [4:0] r0, input [6:0] o);
        enc_u = {im, r0, o};
    endfunction
    function [31:0] enc_j(input [20:0] im, input [4:0] r0, input [6:0] o);
        enc_j = {im[20], im[10:1], im[11], im[19:12], r0, o};
    endfunction

    // ---------------- the rules: what class is this word? ----------------
    function integer cls(input [31:0] w);
        reg [6:0] o, f7; reg [2:0] f3;
        begin
            o = w[6:0]; f3 = w[14:12]; f7 = w[31:25];
            cls = C_ILL;
            case (o)
                7'b0110111: cls = C_LUI;
                7'b1101111: cls = C_JAL;
                7'b1100111: if (f3 == 0) cls = C_JALR;
                7'b1100011: if (f3 != 3'd2 && f3 != 3'd3) cls = C_BR;
                7'b0000011: if (f3 == 0 || f3 == 1 || f3 == 2 || f3 == 4 || f3 == 5) cls = C_LD;
                7'b0100011: if (f3 <= 3'd2) cls = C_ST;
                7'b0010011: begin
                    if (f3 == 3'd1)      begin if (f7 == 7'b0000000) cls = C_SLLI; end
                    else if (f3 == 3'd5) begin if (f7 == 7'b0000000) cls = C_SRLI;
                                               else if (f7 == 7'b0100000) cls = C_SRAI; end
                    else cls = C_ADDI;
                end
                7'b0110011: begin
                    if (f7 == 7'b0000001) cls = f3[2] ? C_DIV : C_MUL;
                    else if (f7 == 7'b0000000) cls = C_R;
                    else if (f7 == 7'b0100000 && (f3 == 3'd0 || f3 == 3'd5)) cls = C_RALT;
                end
                default: cls = C_ILL;
            endcase
        end
    endfunction

    // immediates assembled bit by bit from the manual's field lists
    function [31:0] gimm(input [31:0] w, input integer kind);   // kind 0=I 1=S 2=B 3=U 4=J
        reg [31:0] r; integer k;
        begin
            r = 0;
            case (kind)
                0: begin r[11:0] = w[31:20]; for (k = 12; k < 32; k = k + 1) r[k] = w[31]; end
                1: begin r[11:5] = w[31:25]; r[4:0] = w[11:7]; for (k = 12; k < 32; k = k + 1) r[k] = w[31]; end
                2: begin r[12] = w[31]; r[10:5] = w[30:25]; r[4:1] = w[11:8]; r[11] = w[7];
                         for (k = 13; k < 32; k = k + 1) r[k] = w[31]; end
                3: begin r[31:12] = w[31:12]; end
                default: begin r[20] = w[31]; r[10:1] = w[30:21]; r[11] = w[20]; r[19:12] = w[19:12];
                         for (k = 21; k < 32; k = k + 1) r[k] = w[31]; end
            endcase
            gimm = r;
        end
    endfunction

    // ---------------- apply a word and compare every output with the rules ----------------
    task verify(input [31:0] w);
        integer c; reg rdnz;
        reg e_ill, e_hasrd, e_u1, e_u2, e_ui, e_br, e_jal, e_jalr, chk_op;
        reg [2:0] e_fu; reg [4:0] e_op; reg [31:0] e_imm; integer imm_mode;   // 0 none, 1 full, 2 low 5 bits
        reg alt;
        begin
            instr = w; #1;
            c = cls(w); rdnz = (w[11:7] != 5'd0);
            e_ill = (c == C_ILL); e_hasrd = 0; e_u1 = 0; e_u2 = 0; e_ui = 0; e_br = 0; e_jal = 0; e_jalr = 0;
            e_fu = F_JUMP; e_op = 0; chk_op = 0; e_imm = 0; imm_mode = 0;
            alt = w[30] && (c == C_RALT || c == C_SRAI);
            case (c)
                C_LUI:  begin e_fu = F_ALU; chk_op = 1; e_op = 5'd0; e_hasrd = rdnz; e_ui = 1;
                              e_imm = gimm(w,3); imm_mode = 1; end
                C_JAL:  begin e_fu = F_JUMP; e_hasrd = rdnz; e_jal = 1; e_imm = gimm(w,4); imm_mode = 1; end
                C_JALR: begin e_fu = F_JUMP; e_hasrd = rdnz; e_u1 = 1; e_jalr = 1; e_imm = gimm(w,0); imm_mode = 1; end
                C_BR:   begin e_fu = F_BRANCH; chk_op = 1; e_op = {2'b10, w[14:12]}; e_u1 = 1; e_u2 = 1; e_br = 1;
                              e_imm = gimm(w,2); imm_mode = 1; end
                C_LD:   begin e_fu = F_LOAD; chk_op = 1; e_op = {2'b00, w[14:12]}; e_hasrd = rdnz; e_u1 = 1;
                              e_imm = gimm(w,0); imm_mode = 1; end
                C_ST:   begin e_fu = F_STORE; chk_op = 1; e_op = {2'b00, w[14:12]}; e_u1 = 1; e_u2 = 1;
                              e_imm = gimm(w,1); imm_mode = 1; end
                C_ADDI: begin e_fu = F_ALU; chk_op = 1; e_op = {2'b00, w[14:12]}; e_hasrd = rdnz; e_u1 = 1; e_ui = 1;
                              e_imm = gimm(w,0); imm_mode = 1; end
                C_SLLI, C_SRLI, C_SRAI:
                        begin e_fu = F_ALU; chk_op = 1; e_op = {1'b0, alt, w[14:12]}; e_hasrd = rdnz; e_u1 = 1; e_ui = 1;
                              e_imm = gimm(w,0); imm_mode = 2; end
                C_R, C_RALT:
                        begin e_fu = F_ALU; chk_op = 1; e_op = {1'b0, alt, w[14:12]}; e_hasrd = rdnz; e_u1 = 1; e_u2 = 1; end
                C_MUL:  begin e_fu = F_MUL; chk_op = 1; e_op = {2'b00, w[14:12]}; e_hasrd = rdnz; e_u1 = 1; e_u2 = 1; end
                C_DIV:  begin e_fu = F_DIV; chk_op = 1; e_op = {2'b00, w[14:12]}; e_hasrd = rdnz; e_u1 = 1; e_u2 = 1; end
                default: ;
            endcase
            chk(rs1 === w[19:15] && rs2 === w[24:20] && rd === w[11:7], "register fields");
            chk(illegal === e_ill,       "illegal");
            chk(fu_class === e_fu,       "fu_class");
            chk(has_rd === e_hasrd,      "has_rd");
            chk(uses_rs1 === e_u1,       "uses_rs1");
            chk(uses_rs2 === e_u2,       "uses_rs2");
            chk(use_imm === e_ui,        "use_imm");
            chk(is_branch === e_br,      "is_branch");
            chk(is_jal === e_jal,        "is_jal");
            chk(is_jalr === e_jalr,      "is_jalr");
            if (chk_op) chk(op === e_op, "op");
            if (imm_mode == 1) chk(imm === e_imm, "imm");
            if (imm_mode == 2) chk(imm[4:0] === e_imm[4:0], "imm shamt");
        end
    endtask

    // ---------------- a few instructions with known encodings and known results ----------------
    task known(input [31:0] w, input [2:0] fu, input [4:0] o, input [31:0] im, input check_imm);
        begin
            verify(w);
            chk(illegal === 1'b0, "known: legal");
            chk(fu_class === fu,  "known: fu_class");
            chk(op === o,         "known: op");
            if (check_imm) chk(imm === im, "known: imm");
        end
    endtask

    integer n, i, o_, f3_, f7i;
    reg [31:0] w, rnd;
    reg [4:0]  r0, r1, r2;
    reg [11:0] im12; reg [12:0] im13; reg [20:0] im21; reg [19:0] im20;
    reg [6:0]  f7s [0:7];
    integer seed;
    reg [6:0] legal_opc [0:7];

    initial begin
        #1;
        // ---- 1. known encodings ----
        known(32'h00500093, F_ALU,    5'b00000, 32'd5,         1);   // addi  x1,x0,5
        known(32'hFFF08093, F_ALU,    5'b00000, 32'hFFFFFFFF,  1);   // addi  x1,x1,-1
        known(32'h002081B3, F_ALU,    5'b00000, 0,             0);   // add   x3,x1,x2
        known(32'h402081B3, F_ALU,    5'b01000, 0,             0);   // sub   x3,x1,x2   (alt)
        known(32'h4020D1B3, F_ALU,    5'b01101, 0,             0);   // sra   x3,x1,x2   (alt)
        known(32'h0020D1B3, F_ALU,    5'b00101, 0,             0);   // srl   x3,x1,x2
        known(32'h4030D193, F_ALU,    5'b01101, 0,             0);   // srai  x3,x1,3
        known(32'h0030D193, F_ALU,    5'b00101, 0,             0);   // srli  x3,x1,3
        known(32'h00309193, F_ALU,    5'b00001, 0,             0);   // slli  x3,x1,3
        known(32'h123452B7, F_ALU,    5'b00000, 32'h12345000,  1);   // lui   x5,0x12345
        known(32'h008000EF, F_JUMP,   5'b00000, 32'd8,         1);   // jal   x1,+8
        known(32'hFF9FF0EF, F_JUMP,   5'b00000, 32'hFFFFFFF8,  1);   // jal   x1,-8
        known(32'h00008067, F_JUMP,   5'b00000, 32'd0,         1);   // jalr  x0,0(x1)
        known(32'h00208463, F_BRANCH, 5'b10000, 32'd8,         1);   // beq   x1,x2,+8
        known(32'hFE209EE3, F_BRANCH, 5'b10001, 32'hFFFFFFFC,  1);   // bne   x1,x2,-4
        known(32'h0020D463, F_BRANCH, 5'b10101, 32'd8,         1);   // bge   x1,x2,+8
        known(32'h0080A283, F_LOAD,   5'b00010, 32'd8,         1);   // lw    x5,8(x1)
        known(32'h0050A623, F_STORE,  5'b00010, 32'd12,        1);   // sw    x5,12(x1)
        known(32'h022081B3, F_MUL,    5'b00000, 0,             0);   // mul   x3,x1,x2
        known(32'h0220C1B3, F_DIV,    5'b00100, 0,             0);   // div   x3,x1,x2
        known(32'h0220F1B3, F_DIV,    5'b00111, 0,             0);   // remu  x3,x1,x2
        known(32'h022091B3, F_MUL,    5'b00001, 0,             0);   // mulh  x3,x1,x2
        // addi whose immediate happens to look like funct7 = 0100000 / 0000001: still a plain ADDI, still legal
        known(enc_i(12'h400, 5'd1, 3'd0, 5'd2, 7'b0010011), F_ALU, 5'b00000, 32'h400, 1);
        known(enc_i(12'h020, 5'd1, 3'd0, 5'd2, 7'b0010011), F_ALU, 5'b00000, 32'h020, 1);
        known(enc_i(12'hC00, 5'd1, 3'd4, 5'd2, 7'b0010011), F_ALU, 5'b00100, 32'hFFFFFC00, 1);  // xori
        // rd = x0
        verify(32'h00000013); chk(has_rd === 1'b0, "nop: has_rd = 0");
        verify(32'h00008067); chk(has_rd === 1'b0, "ret: has_rd = 0");
        // illegal ones
        verify(32'h00000000); chk(illegal === 1'b1, "all zeros is illegal");
        verify(32'hFFFFFFFF); chk(illegal === 1'b1, "all ones is illegal");
        verify(32'h00000017); chk(illegal === 1'b1, "auipc is not implemented");
        verify(32'h0000000F); chk(illegal === 1'b1, "fence is not implemented");
        verify(32'h00000073); chk(illegal === 1'b1, "ecall is not implemented");
        verify(32'h0000B283); chk(illegal === 1'b1, "ld/lwu-like funct3 = 3 is illegal");
        verify(32'h0050C623); chk(illegal === 1'b1, "store funct3 = 4 is illegal");
        verify(32'h00209463); chk(illegal === 1'b0, "bne is legal (control)");
        verify(32'h00209463 ^ 32'h00002000); chk(illegal === 1'b1, "branch funct3 = 3 is illegal");
        verify(32'h00109067);  chk(illegal === 1'b1, "jalr funct3 != 0 is illegal");
        verify(32'h40309193);  chk(illegal === 1'b1, "slli with inst[30] set is illegal");
        verify(32'h20309193);  chk(illegal === 1'b1, "slli with inst[29] set is illegal");
        verify(32'h0220B1B3); chk(illegal === 1'b0, "mulhu is legal (control)");
        verify(32'h4220B1B3);  chk(illegal === 1'b1, "funct7 = 0100001 is illegal");
        verify(32'h402091B3);  chk(illegal === 1'b1, "sll with funct7 = 0100000 is illegal");
        verify(32'h4020A1B3);  chk(illegal === 1'b1, "slt with funct7 = 0100000 is illegal");
        verify(32'h0420F1B3);  chk(illegal === 1'b1, "and with funct7 = 0000010 is illegal");

        // ---- 2. built from random fields: the decoder must give the fields back ----
        seed = 12345;
        for (n = 0; n < 4000; n = n + 1) begin
            rnd = $random(seed); r0 = $random(seed); r1 = $random(seed); r2 = $random(seed);
            im12 = $random(seed); im13 = $random(seed); im13[0] = 1'b0; im21 = $random(seed); im21[0] = 1'b0;
            im20 = $random(seed);
            // U-type
            w = enc_u(im20, r0, 7'b0110111); verify(w);
            chk(imm === {im20, 12'd0} && rd === r0, "lui imm/rd round trip");
            // J-type
            w = enc_j(im21, r0, 7'b1101111); verify(w);
            chk(imm === {{11{im21[20]}}, im21} && rd === r0, "jal imm/rd round trip");
            // JALR
            w = enc_i(im12, r1, 3'd0, r0, 7'b1100111); verify(w);
            chk(imm === {{20{im12[11]}}, im12} && rs1 === r1 && rd === r0, "jalr round trip");
            // BRANCH, six funct3
            case (n % 6) 0: f3_ = 0; 1: f3_ = 1; 2: f3_ = 4; 3: f3_ = 5; 4: f3_ = 6; default: f3_ = 7; endcase
            w = enc_b(im13, r2, r1, f3_[2:0], 7'b1100011); verify(w);
            chk(imm === {{19{im13[12]}}, im13} && rs1 === r1 && rs2 === r2, "branch round trip");
            // LOAD
            case (n % 5) 0: f3_ = 0; 1: f3_ = 1; 2: f3_ = 2; 3: f3_ = 4; default: f3_ = 5; endcase
            w = enc_i(im12, r1, f3_[2:0], r0, 7'b0000011); verify(w);
            chk(imm === {{20{im12[11]}}, im12} && rs1 === r1 && rd === r0, "load round trip");
            // STORE
            f3_ = n % 3;
            w = enc_s(im12, r2, r1, f3_[2:0], 7'b0100011); verify(w);
            chk(imm === {{20{im12[11]}}, im12} && rs1 === r1 && rs2 === r2, "store round trip");
            // ARITHI (all funct3; shifts get a legal funct7)
            f3_ = n % 8;
            if (f3_ == 1) w = enc_i({7'b0000000, r2}, r1, 3'd1, r0, 7'b0010011);
            else if (f3_ == 5) w = enc_i({(n[3] ? 7'b0100000 : 7'b0000000), r2}, r1, 3'd5, r0, 7'b0010011);
            else w = enc_i(im12, r1, f3_[2:0], r0, 7'b0010011);
            verify(w);
            if (f3_ != 1 && f3_ != 5) chk(imm === {{20{im12[11]}}, im12}, "arithi imm round trip");
            else chk(imm[4:0] === r2, "shift amount round trip");
            // ARITHR, M extension
            f3_ = n % 8;
            w = enc_r(7'b0000001, r2, r1, f3_[2:0], r0, 7'b0110011); verify(w);
            w = enc_r((f3_ == 0 || f3_ == 5) ? (n[4] ? 7'b0100000 : 7'b0000000) : 7'b0000000, r2, r1, f3_[2:0], r0, 7'b0110011);
            verify(w);
        end

        // ---- 3. every opcode x funct3 x funct7 ----
        f7s[0] = 7'b0000000; f7s[1] = 7'b0100000; f7s[2] = 7'b0000001; f7s[3] = 7'b1111111;
        f7s[4] = 7'b1000000; f7s[5] = 7'b0100001; f7s[6] = 7'b0000010; f7s[7] = 7'b0010000;
        for (o_ = 0; o_ < 128; o_ = o_ + 1)
            for (f3_ = 0; f3_ < 8; f3_ = f3_ + 1)
                for (f7i = 0; f7i < 8; f7i = f7i + 1) begin
                    rnd = $random(seed);
                    verify({f7s[f7i], rnd[24:15] == 0 ? 10'd37 : rnd[24:15], f3_[2:0], 5'd0 + rnd[4:0], o_[6:0]});
                    verify({f7s[f7i], 5'd7, 5'd9, f3_[2:0], 5'd0, o_[6:0]});     // rd = x0
                end

        // ---- 4. 60k random words, many of them with a legal opcode ----
        legal_opc[0] = 7'b0110111; legal_opc[1] = 7'b1101111; legal_opc[2] = 7'b1100111; legal_opc[3] = 7'b1100011;
        legal_opc[4] = 7'b0000011; legal_opc[5] = 7'b0100011; legal_opc[6] = 7'b0010011; legal_opc[7] = 7'b0110011;
        for (n = 0; n < 60000; n = n + 1) begin
            rnd = $random(seed);
            if (n % 4 == 0) verify(rnd);
            else verify({rnd[31:7], legal_opc[rnd[6:4] ^ rnd[2:0]]});
        end

        $display("%0d checks, %0d errors -> %0s", checks, errors, errors == 0 ? "PASS" : "FAIL");
        $finish;
    end
    initial begin #2_000_000_000; $display("TIMEOUT"); $finish; end
endmodule
