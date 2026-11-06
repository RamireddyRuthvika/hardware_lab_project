// core.v - top-level wiring only (plus the two performance counters).
 
module core #(
    parameter IMEM_FILE = "",          // program, e.g. "imem.hex" (path as the simulator / Vivado sees it)
    parameter DMEM_FILE = "",          // initial data, e.g. "dmem.hex"
    parameter PRED_MODE = 3,            // branch prediction: 0 = not taken, 1 = taken, 2 = backward taken / forward not taken, 3 = history table (2-bit counters)
    parameter OPT       = 31            // speed options (bit mask, 0 = the original timing):
                                        //   bit 0: dependent ALU operations issue back to back (early wake-up + bypass)
                                        //   bit 1: load / store address generated when the base arrives (one cycle faster loads and stores)
                                        //   bit 2: a load result wakes dependent ALU operations one cycle early
                                        //   bit 3: fast fetch: JAL / predicted-taken branches redirect fetch with no bubble, flush refills one cycle sooner
                                        //   bit 4: the common data bus serves the OLDEST finished instruction first (instead of a fixed priority)
) (
    // (OPT bits are decoded below)
    input  wire clk,
    input  wire reset_n,
    output wire core_halt,
    output wire dbg_commit_valid,
    output wire [4:0]  dbg_commit_rd,
    output wire [31:0] dbg_commit_data,
    output wire dbg_flush,
    output wire dbg_rf_we,
    output wire dbg_br_commit,
    output wire dbg_br_taken,
    output reg  [31:0] cycle_count,
    output reg  [31:0] instr_count
);
 
    wire alloc_exc;
    wire [4:0] alloc_rd;
    wire alloc_ready;
    wire [31:0] alloc_target;
    wire [1:0] alloc_type;
    wire [31:0] alloc_value;
    wire [31:0] alu0_data;
    wire alu0_grant;
    wire alu0_issue_ok;
    wire [4:0] alu0_issue_op;
    wire [31:0] alu0_issue_src1;
    wire [31:0] alu0_issue_src2;
    wire [3:0] alu0_issue_tag;
    wire alu0_issue_valid;
    wire alu0_req;
    wire [3:0] alu0_tag;
    wire alu0_taken;
    wire [31:0] alu1_data;
    wire alu1_grant;
    wire alu1_issue_ok;
    wire [4:0] alu1_issue_op;
    wire [31:0] alu1_issue_src1;
    wire [31:0] alu1_issue_src2;
    wire [3:0] alu1_issue_tag;
    wire alu1_issue_valid;
    wire alu1_req;
    wire [3:0] alu1_tag;
    wire alu1_taken;
    wire [31:0] cdb_data;
    wire [3:0] cdb_tag;
    wire cdb_taken;
    wire cdb_valid;
    wire [31:0] disp_imm;
    wire [4:0] disp_op;
    wire [31:0] disp_src1;
    wire disp_src1_rdy;
    wire [31:0] disp_src2;
    wire disp_src2_rdy;
    wire [3:0] disp_tag;
    wire [31:0] div_data;
    wire div_grant;
    wire div_issue_ok;
    wire [4:0] div_issue_op;
    wire [31:0] div_issue_src1;
    wire [31:0] div_issue_src2;
    wire [3:0] div_issue_tag;
    wire div_issue_valid;
    wire div_req;
    wire [3:0] div_tag;
    wire [3:0] dmem_be;
    wire [31:0] dmem_raddr;
    wire [31:0] dmem_rdata;
    wire dmem_re;
    wire [31:0] dmem_waddr;
    wire [31:0] dmem_wdata;
    wire dmem_we;
    wire [31:0] flush_pc;
    wire flush_valid;
    wire head_exc;
    wire [4:0] head_rd;
    wire [3:0] head_tag;
    wire head_taken;
    wire head_pred;
    wire alloc_pred;
    wire [31:0] head_target;
    wire [1:0] head_type;
    wire head_valid;
    wire [31:0] head_value;
    wire [31:0] imem_addr;
    wire [31:0] imem_rdata;
    wire iq_exc;
    wire iq_pre;
    wire iq_pred;
    wire iq_full;
    wire [31:0] iq_instr;
    wire [31:0] iq_pc;
    wire iq_pop;
    wire iq_valid;
    wire [31:0] jump_pc;
    wire jump_valid;
    wire [31:0] ld_data;
    wire ld_grant;
    wire ld_req;
    wire [3:0] ld_tag;
    wire lq_full;
    wire lq_wr;
    wire [31:0] mul_data;
    wire mul_grant;
    wire mul_issue_ok;
    wire [4:0] mul_issue_op;
    wire [31:0] mul_issue_src1;
    wire [31:0] mul_issue_src2;
    wire [3:0] mul_issue_tag;
    wire mul_issue_valid;
    wire mul_req;
    wire [3:0] mul_tag;
    wire [3:0] peek_tag1;
    wire [3:0] peek_tag2;
    wire rat_clr_en;
    wire [4:0] rat_clr_rd;
    wire [3:0] rat_clr_tag;
    wire rat_wr_en;
    wire [4:0] rat_wr_rd;
    wire [3:0] rat_wr_tag;
    wire [31:0] rf_rdata1;
    wire [31:0] rf_rdata2;
    wire [4:0] rf_waddr;
    wire [31:0] rf_wdata;
    wire rf_we;
    wire rob_alloc;
    wire rob_full;
    wire rob_pop;
    wire rob_rdy1;
    wire rob_rdy2;
    wire [3:0] rob_tail_tag;
    wire [31:0] rob_val1;
    wire [31:0] rob_val2;
    wire rs1_busy;
    wire [4:0] rs1_idx;
    wire [3:0] rs1_tag;
    wire rs2_busy;
    wire [4:0] rs2_idx;
    wire [3:0] rs2_tag;
    wire rs_alu0_full;
    wire rs_alu0_wr;
    wire rs_alu1_full;
    wire rs_alu1_wr;
    wire rs_div_full;
    wire rs_div_wr;
    wire rs_mul_full;
    wire rs_mul_wr;
    wire [3:0] sq_done_tag;
    wire sq_done_valid;
    wire sq_full;
    wire sq_wr;
    wire st_commit;
 
    wire OPT_FW   = OPT[0];
    wire OPT_AGEN = OPT[1];
    wire OPT_LDW  = OPT[2];
    wire        ld_early_valid;
    wire [3:0]  ld_early_tag;
    // fast wake-up: ALU operations that issue this cycle (their result is in the ALU output register next cycle)
    wire        e0_valid = alu0_issue_valid & ~alu0_issue_op[4];      // branches produce no register value
    wire        e1_valid = alu1_issue_valid & ~alu1_issue_op[4];
 
    // ---- PRED_MODE 3 (history table in ifetch): training at commit ----
    // The table is indexed with the branch's pc; the ROB does not keep the pc, so a small side table remembers the
    // table index of every ROB entry (written when the branch is dispatched, read when it retires).
    localparam BHT_BITS = 6;
    reg [BHT_BITS-1:0] bpc [0:15];
    always @(posedge clk) if (rob_alloc) bpc[rob_tail_tag] <= iq_pc[BHT_BITS+1:2];
 
    ifetch #(.FAST(OPT[3]), .PRED_MODE(PRED_MODE), .BHT_BITS(BHT_BITS)) u_ifetch (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .flush_pc(flush_pc),
        .jump_valid(jump_valid),
        .jump_pc(jump_pc),
        .iq_pop(iq_pop),
        .imem_rdata(imem_rdata),
        .imem_addr(imem_addr),
        .iq_valid(iq_valid),
        .iq_instr(iq_instr),
        .iq_pc(iq_pc),
        .iq_exc(iq_exc),
        .iq_pre(iq_pre),
        .iq_pred(iq_pred),
        .bht_we(dbg_commit_valid & (head_type == 2'd2)),
        .bht_idx(bpc[head_tag]),
        .bht_taken(head_taken),
        .iq_full(iq_full)
    );
 
    imem #(.INIT_FILE(IMEM_FILE)) u_imem (
        .clk(clk),
        .imem_addr(imem_addr),
        .imem_rdata(imem_rdata)
    );
 
    dmem #(.INIT_FILE(DMEM_FILE)) u_dmem (
        .clk(clk),
        .dmem_re(dmem_re),
        .dmem_raddr(dmem_raddr),
        .dmem_rdata(dmem_rdata),
        .dmem_we(dmem_we),
        .dmem_waddr(dmem_waddr),
        .dmem_wdata(dmem_wdata),
        .dmem_be(dmem_be)
    );
 
    id_stage #(.PRED_MODE(PRED_MODE)) u_id (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .iq_valid(iq_valid),
        .iq_instr(iq_instr),
        .iq_pc(iq_pc),
        .iq_exc(iq_exc),
        .iq_pre(iq_pre),
        .iq_pred(iq_pred),
        .rs1_busy(rs1_busy),
        .rs1_tag(rs1_tag),
        .rs2_busy(rs2_busy),
        .rs2_tag(rs2_tag),
        .rf_rdata1(rf_rdata1),
        .rf_rdata2(rf_rdata2),
        .rob_rdy1(rob_rdy1),
        .rob_val1(rob_val1),
        .rob_rdy2(rob_rdy2),
        .rob_val2(rob_val2),
        .rob_tail_tag(rob_tail_tag),
        .rob_full(rob_full),
        .rs_alu0_full(rs_alu0_full),
        .rs_alu1_full(rs_alu1_full),
        .rs_mul_full(rs_mul_full),
        .rs_div_full(rs_div_full),
        .lq_full(lq_full),
        .sq_full(sq_full),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .iq_pop(iq_pop),
        .jump_valid(jump_valid),
        .jump_pc(jump_pc),
        .rs1_idx(rs1_idx),
        .rs2_idx(rs2_idx),
        .peek_tag1(peek_tag1),
        .peek_tag2(peek_tag2),
        .rat_wr_en(rat_wr_en),
        .rat_wr_rd(rat_wr_rd),
        .rat_wr_tag(rat_wr_tag),
        .rob_alloc(rob_alloc),
        .alloc_type(alloc_type),
        .alloc_rd(alloc_rd),
        .alloc_value(alloc_value),
        .alloc_ready(alloc_ready),
        .alloc_target(alloc_target),
        .alloc_pred(alloc_pred),
        .alloc_exc(alloc_exc),
        .disp_tag(disp_tag),
        .disp_op(disp_op),
        .disp_src1_rdy(disp_src1_rdy),
        .disp_src1(disp_src1),
        .disp_src2_rdy(disp_src2_rdy),
        .disp_src2(disp_src2),
        .disp_imm(disp_imm),
        .rs_alu0_wr(rs_alu0_wr),
        .rs_alu1_wr(rs_alu1_wr),
        .rs_mul_wr(rs_mul_wr),
        .rs_div_wr(rs_div_wr),
        .lq_wr(lq_wr),
        .sq_wr(sq_wr)
    );
 
    rat u_rat (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .rs1_idx(rs1_idx),
        .rs2_idx(rs2_idx),
        .rs1_busy(rs1_busy),
        .rs1_tag(rs1_tag),
        .rs2_busy(rs2_busy),
        .rs2_tag(rs2_tag),
        .rat_wr_en(rat_wr_en),
        .rat_wr_rd(rat_wr_rd),
        .rat_wr_tag(rat_wr_tag),
        .rat_clr_en(rat_clr_en),
        .rat_clr_rd(rat_clr_rd),
        .rat_clr_tag(rat_clr_tag)
    );
 
    regfile u_regfile (
        .clk(clk),
        .rs1_idx(rs1_idx),
        .rs2_idx(rs2_idx),
        .rf_rdata1(rf_rdata1),
        .rf_rdata2(rf_rdata2),
        .rf_we(rf_we),
        .rf_waddr(rf_waddr),
        .rf_wdata(rf_wdata)
    );
 
    rs #(.N(3), .EARLY(OPT[0])) u_alu0_rs (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .rs_wr(rs_alu0_wr),
        .disp_tag(disp_tag),
        .disp_op(disp_op),
        .disp_src1_rdy(disp_src1_rdy),
        .disp_src1(disp_src1),
        .disp_src2_rdy(disp_src2_rdy),
        .disp_src2(disp_src2),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .e0_valid(e0_valid),
        .e0_tag(alu0_issue_tag),
        .e1_valid(e1_valid),
        .e1_tag(alu1_issue_tag),
        .e2_valid(OPT_LDW & ld_early_valid),
        .e2_tag(ld_early_tag),
        .byp0_data(alu0_data),
        .byp1_data(alu1_data),
        .byp2_data(ld_data),
        .fu_ready(alu0_issue_ok),
        .rs_full(rs_alu0_full),
        .issue_valid(alu0_issue_valid),
        .issue_tag(alu0_issue_tag),
        .issue_op(alu0_issue_op),
        .issue_src1(alu0_issue_src1),
        .issue_src2(alu0_issue_src2)
    );
 
    rs #(.N(3), .EARLY(OPT[0])) u_alu1_rs (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .rs_wr(rs_alu1_wr),
        .disp_tag(disp_tag),
        .disp_op(disp_op),
        .disp_src1_rdy(disp_src1_rdy),
        .disp_src1(disp_src1),
        .disp_src2_rdy(disp_src2_rdy),
        .disp_src2(disp_src2),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .e0_valid(e0_valid),
        .e0_tag(alu0_issue_tag),
        .e1_valid(e1_valid),
        .e1_tag(alu1_issue_tag),
        .e2_valid(OPT_LDW & ld_early_valid),
        .e2_tag(ld_early_tag),
        .byp0_data(alu0_data),
        .byp1_data(alu1_data),
        .byp2_data(ld_data),
        .fu_ready(alu1_issue_ok),
        .rs_full(rs_alu1_full),
        .issue_valid(alu1_issue_valid),
        .issue_tag(alu1_issue_tag),
        .issue_op(alu1_issue_op),
        .issue_src1(alu1_issue_src1),
        .issue_src2(alu1_issue_src2)
    );
 
    rs #(.N(2)) u_mul_rs (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .rs_wr(rs_mul_wr),
        .disp_tag(disp_tag),
        .disp_op(disp_op),
        .disp_src1_rdy(disp_src1_rdy),
        .disp_src1(disp_src1),
        .disp_src2_rdy(disp_src2_rdy),
        .disp_src2(disp_src2),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .e0_valid(1'b0),
        .e0_tag(4'd0),
        .e1_valid(1'b0),
        .e1_tag(4'd0),
        .e2_valid(1'b0),
        .e2_tag(4'd0),
        .byp0_data(32'd0),
        .byp1_data(32'd0),
        .byp2_data(32'd0),
        .fu_ready(mul_issue_ok),
        .rs_full(rs_mul_full),
        .issue_valid(mul_issue_valid),
        .issue_tag(mul_issue_tag),
        .issue_op(mul_issue_op),
        .issue_src1(mul_issue_src1),
        .issue_src2(mul_issue_src2)
    );
 
    rs #(.N(2)) u_div_rs (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .rs_wr(rs_div_wr),
        .disp_tag(disp_tag),
        .disp_op(disp_op),
        .disp_src1_rdy(disp_src1_rdy),
        .disp_src1(disp_src1),
        .disp_src2_rdy(disp_src2_rdy),
        .disp_src2(disp_src2),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .e0_valid(1'b0),
        .e0_tag(4'd0),
        .e1_valid(1'b0),
        .e1_tag(4'd0),
        .e2_valid(1'b0),
        .e2_tag(4'd0),
        .byp0_data(32'd0),
        .byp1_data(32'd0),
        .byp2_data(32'd0),
        .fu_ready(div_issue_ok),
        .rs_full(rs_div_full),
        .issue_valid(div_issue_valid),
        .issue_tag(div_issue_tag),
        .issue_op(div_issue_op),
        .issue_src1(div_issue_src1),
        .issue_src2(div_issue_src2)
    );
 
    alu u_alu0 (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .issue_valid(alu0_issue_valid),
        .issue_tag(alu0_issue_tag),
        .issue_op(alu0_issue_op),
        .issue_src1(alu0_issue_src1),
        .issue_src2(alu0_issue_src2),
        .cdb_grant(alu0_grant),
        .issue_ok(alu0_issue_ok),
        .out_valid(alu0_req),
        .out_tag(alu0_tag),
        .out_data(alu0_data),
        .out_taken(alu0_taken)
    );
 
    alu u_alu1 (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .issue_valid(alu1_issue_valid),
        .issue_tag(alu1_issue_tag),
        .issue_op(alu1_issue_op),
        .issue_src1(alu1_issue_src1),
        .issue_src2(alu1_issue_src2),
        .cdb_grant(alu1_grant),
        .issue_ok(alu1_issue_ok),
        .out_valid(alu1_req),
        .out_tag(alu1_tag),
        .out_data(alu1_data),
        .out_taken(alu1_taken)
    );
 
    mul u_mul (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .issue_valid(mul_issue_valid),
        .issue_tag(mul_issue_tag),
        .issue_op(mul_issue_op[2:0]),
        .issue_src1(mul_issue_src1),
        .issue_src2(mul_issue_src2),
        .cdb_grant(mul_grant),
        .issue_ok(mul_issue_ok),
        .out_valid(mul_req),
        .out_tag(mul_tag),
        .out_data(mul_data)
    );
 
    div u_div (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .issue_valid(div_issue_valid),
        .issue_tag(div_issue_tag),
        .issue_op(div_issue_op[2:0]),
        .issue_src1(div_issue_src1),
        .issue_src2(div_issue_src2),
        .cdb_grant(div_grant),
        .issue_ok(div_issue_ok),
        .out_valid(div_req),
        .out_tag(div_tag),
        .out_data(div_data)
    );
 
    lsq #(.AGEN(OPT[1])) u_lsq (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .lq_wr(lq_wr),
        .sq_wr(sq_wr),
        .disp_tag(disp_tag),
        .disp_op(disp_op),
        .disp_src1_rdy(disp_src1_rdy),
        .disp_src1(disp_src1),
        .disp_src2_rdy(disp_src2_rdy),
        .disp_src2(disp_src2),
        .disp_imm(disp_imm),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .dmem_rdata(dmem_rdata),
        .dmem_re(dmem_re),
        .dmem_raddr(dmem_raddr),
        .dmem_we(dmem_we),
        .dmem_waddr(dmem_waddr),
        .dmem_wdata(dmem_wdata),
        .dmem_be(dmem_be),
        .st_commit(st_commit),
        .ld_grant(ld_grant),
        .lq_full(lq_full),
        .sq_full(sq_full),
        .sq_done_valid(sq_done_valid),
        .sq_done_tag(sq_done_tag),
        .ld_out_valid(ld_req),
        .ld_out_tag(ld_tag),
        .ld_out_data(ld_data),
        .ld_early_valid(ld_early_valid),
        .ld_early_tag(ld_early_tag)
    );
 
    cdb #(.AGE(OPT[4])) u_cdb (
        .flush_valid(flush_valid),
        .head_tag(head_tag),
        .alu0_req(alu0_req),
        .alu0_tag(alu0_tag),
        .alu0_data(alu0_data),
        .alu0_taken(alu0_taken),
        .alu1_req(alu1_req),
        .alu1_tag(alu1_tag),
        .alu1_data(alu1_data),
        .alu1_taken(alu1_taken),
        .mul_req(mul_req),
        .mul_tag(mul_tag),
        .mul_data(mul_data),
        .div_req(div_req),
        .div_tag(div_tag),
        .div_data(div_data),
        .ld_req(ld_req),
        .ld_tag(ld_tag),
        .ld_data(ld_data),
        .alu0_grant(alu0_grant),
        .alu1_grant(alu1_grant),
        .mul_grant(mul_grant),
        .div_grant(div_grant),
        .ld_grant(ld_grant),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .cdb_taken(cdb_taken)
    );
 
    rob u_rob (
        .clk(clk),
        .reset_n(reset_n),
        .flush_valid(flush_valid),
        .rob_alloc(rob_alloc),
        .alloc_type(alloc_type),
        .alloc_rd(alloc_rd),
        .alloc_value(alloc_value),
        .alloc_ready(alloc_ready),
        .alloc_target(alloc_target),
        .alloc_pred(alloc_pred),
        .alloc_exc(alloc_exc),
        .rob_tail_tag(rob_tail_tag),
        .rob_full(rob_full),
        .cdb_valid(cdb_valid),
        .cdb_tag(cdb_tag),
        .cdb_data(cdb_data),
        .cdb_taken(cdb_taken),
        .sq_done_valid(sq_done_valid),
        .sq_done_tag(sq_done_tag),
        .peek_tag1(peek_tag1),
        .peek_tag2(peek_tag2),
        .rob_rdy1(rob_rdy1),
        .rob_val1(rob_val1),
        .rob_rdy2(rob_rdy2),
        .rob_val2(rob_val2),
        .head_valid(head_valid),
        .head_tag(head_tag),
        .head_type(head_type),
        .head_rd(head_rd),
        .head_value(head_value),
        .head_target(head_target),
        .head_pred(head_pred),
        .head_taken(head_taken),
        .head_exc(head_exc),
        .rob_pop(rob_pop)
    );
 
    commit u_commit (
        .head_valid(head_valid),
        .head_tag(head_tag),
        .head_type(head_type),
        .head_rd(head_rd),
        .head_value(head_value),
        .head_target(head_target),
        .head_pred(head_pred),
        .head_taken(head_taken),
        .head_exc(head_exc),
        .rob_pop(rob_pop),
        .rf_we(rf_we),
        .rf_waddr(rf_waddr),
        .rf_wdata(rf_wdata),
        .rat_clr_en(rat_clr_en),
        .rat_clr_rd(rat_clr_rd),
        .rat_clr_tag(rat_clr_tag),
        .st_commit(st_commit),
        .flush_valid(flush_valid),
        .flush_pc(flush_pc),
        .core_halt(core_halt),
        .dbg_commit_valid(dbg_commit_valid)
    );
 
    // debug / trace taps
    assign dbg_commit_rd   = rf_waddr;
    assign dbg_commit_data = rf_wdata;
    assign dbg_flush       = flush_valid;
    assign dbg_rf_we       = rf_we;
    assign dbg_br_commit = dbg_commit_valid & (head_type == 2'd2);
    assign dbg_br_taken  = head_taken;
 
    // performance counters (IPC = instr_count / cycle_count)
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            cycle_count <= 32'd0;
            instr_count <= 32'd0;
        end else begin
            cycle_count <= cycle_count + 32'd1;
            if (dbg_commit_valid) instr_count <= instr_count + 32'd1;
        end
    end
 
endmodule

