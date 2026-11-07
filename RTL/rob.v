
// rob.v
//
// Reorder buffer: 16 entries, circular, in-order retire.
//   tail  : next entry to allocate (its index is the new instruction's rename tag)
//   head  : oldest instruction, the only one allowed to retire
//   valid : entry is allocated        ready : its result (or store address+data) is known
//
// Per entry:  type[1:0]  rd[4:0]  value[31:0]  target[31:0]  pred  taken  exc   (+ valid, ready)
//   type   0 REG    : write rd at commit            (ALU, MUL, DIV, LOAD, JAL/JALR link)
//          1 STORE  : release the store queue head at commit
//          2 BRANCH : taken ? flush to `target` at commit
//          3 NONE   : no architectural effect
//
// Reset is active-low and asynchronous. Priority: reset > flush > normal operation.


module rob (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        flush_valid,         // mispredicted branch at commit: discard everything
 
    // allocate (from ID), one entry per dispatched instruction
    input  wire        rob_alloc,
    input  wire [1:0]  alloc_type,
    input  wire [4:0]  alloc_rd,
    input  wire [31:0] alloc_value,         // JAL/JALR: pc+4, otherwise 0
    input  wire        alloc_ready,         // 1 for JAL/JALR and exceptions
    input  wire [31:0] alloc_target,        // branch: pc to restart from if the prediction is wrong
    input  wire        alloc_pred,          // branch: predicted taken
    input  wire        alloc_exc,
    output wire [3:0]  rob_tail_tag,        // tag the entry being allocated will get
    output wire        rob_full,
 
    // result write (CDB) and store-ready (LSQ)
    input  wire        cdb_valid,
    input  wire [3:0]  cdb_tag,
    input  wire [31:0] cdb_data,
    input  wire        cdb_taken,
    input  wire        sq_done_valid,
    input  wire [3:0]  sq_done_tag,
 
    // operand peek (for ID)
    input  wire [3:0]  peek_tag1,
    input  wire [3:0]  peek_tag2,
    output wire        rob_rdy1,
    output wire [31:0] rob_val1,
    output wire        rob_rdy2,
    output wire [31:0] rob_val2,
 
    // head of the buffer (to commit)
    output wire        head_valid,          // head exists AND is ready to retire
    output wire [3:0]  head_tag,
    output wire [1:0]  head_type,
    output wire [4:0]  head_rd,
    output wire [31:0] head_value,
    output wire [31:0] head_target,
    output wire        head_pred,
    output wire        head_taken,
    output wire        head_exc,
    input  wire        rob_pop              // retire the head
);
 
    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------
    reg [3:0]  head, tail;
    reg [15:0] valid, ready, taken, exc, pred; // one bit per entry (reset to 0)
 
    reg [1:0]  e_type   [0:15];                // data fields: no reset needed,
    reg [4:0]  e_rd     [0:15];                // they are only looked at when
    reg [31:0] e_value  [0:15];                // valid[i] is 1
    reg [31:0] e_target [0:15];
 
    // ------------------------------------------------------------------
    // Event qualifiers (each ignores the event if it makes no sense)
    // ------------------------------------------------------------------
    wire full     = valid[tail];                           // tail caught up with head
    wire alloc_ok = rob_alloc & ~full & ~flush_valid;
    wire pop_ok   = rob_pop   & head_valid & ~flush_valid;
    wire cdb_ok   = cdb_valid     & valid[cdb_tag]     & ~flush_valid;   // stale tags ignored
    wire sq_ok    = sq_done_valid & valid[sq_done_tag] & ~flush_valid;
 
    // ------------------------------------------------------------------
    // Outputs
    // ------------------------------------------------------------------
    
    assign rob_tail_tag = tail;
    assign rob_full     = full;
 
    assign rob_rdy1 = valid[peek_tag1] & ready[peek_tag1];
    assign rob_val1 = e_value[peek_tag1];
    assign rob_rdy2 = valid[peek_tag2] & ready[peek_tag2];
    assign rob_val2 = e_value[peek_tag2];
 
    assign head_valid  = valid[head] & ready[head];
    assign head_tag    = head;
    assign head_type   = e_type[head];
    assign head_rd     = e_rd[head];
    assign head_value  = e_value[head];
    assign head_target = e_target[head];
    assign head_pred   = pred[head];
    assign head_taken  = taken[head];
    assign head_exc    = exc[head];
 
    // ------------------------------------------------------------------
    // Control state: pointers and the one-bit-per-entry flags
    // ------------------------------------------------------------------
    
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            head  <= 4'd0;  tail  <= 4'd0;
            valid <= 16'd0; ready <= 16'd0; taken <= 16'd0; exc <= 16'd0; pred <= 16'd0;
        end else if (flush_valid) begin
            head  <= 4'd0;  tail  <= 4'd0;
            valid <= 16'd0; ready <= 16'd0; taken <= 16'd0; exc <= 16'd0; pred <= 16'd0;
        end else begin
            // allocate at the tail
            if (alloc_ok) begin
                valid[tail] <= 1'b1;
                ready[tail] <= alloc_ready;
                taken[tail] <= 1'b0;
                exc[tail]   <= alloc_exc;
                pred[tail]  <= alloc_pred;
                tail        <= tail + 4'd1;
            end
            // result arrives on the CDB
            if (cdb_ok) begin
                ready[cdb_tag] <= 1'b1;
                taken[cdb_tag] <= cdb_taken;
            end
            // store address+data known
            if (sq_ok)
                ready[sq_done_tag] <= 1'b1;
            // retire the head (last, so it wins over any write to the same entry)
            if (pop_ok) begin
                valid[head] <= 1'b0;
                ready[head] <= 1'b0;
                head        <= head + 4'd1;
            end
        end
    end
 
    // ------------------------------------------------------------------
    // Data fields (no reset)
    // ------------------------------------------------------------------
    
    always @(posedge clk) begin
        if (alloc_ok) begin
            e_type[tail]   <= alloc_type;
            e_rd[tail]     <= alloc_rd;
            e_value[tail]  <= alloc_value;
            e_target[tail] <= alloc_target;
        end
        if (cdb_ok)
            e_value[cdb_tag] <= cdb_data;
    end
 
endmodule
