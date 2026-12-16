//-----------------------------------------------------------------
// psf_extbus : timing of the PS1 external bus (CD-ROM 1F801800, SPU 1F801C00, EXP2 1F802000)
//
// Cycle for cycle the external bus state machine of PSX_MiSTer memorymux.vhd (Robert Peip): the
// delay register of the region (1F801014 SPU / 1F801018 CDROM / 1F80101C EXP2) and COM_DELAY
// (1F801020) give the read / write times, 16 bit regions take two steps for a 32 bit access,
// 8 bit regions up to four, recovery (RecP) and float times delay the next external access.
// Only the timing is made here; the device itself is accessed by iomux as before.
//
// start_i is the clock in which iomux takes the access (memorymux dispatch, cycle 0). The memorymux
// main state (BUSREADEXTERNAL / BUSWRITEEXTERNAL) is main_q from the next clock on.
//   rd_done_o  : memorymux ext_done (read data to the CPU in this memorymux cycle)
//   wr_free_o  : memorymux leaves BUSWRITEEXTERNAL in this cycle (the write is taken, the external
//                bus goes on in the background)
// License: GPLv2
//-----------------------------------------------------------------
module psf_extbus
(
     input           clk_i
    ,input           rst_i

    ,input           start_i         // external access taken
    ,input           start_rd_i      // 1: read, 0: write
    ,input  [  3:0]  start_sel_i     // byte lanes (write mask / read size)
    ,input  [ 13:0]  memctrl_i       // delay register of the region
    ,input  [ 15:0]  com_delay_i     // COM_DELAY (com0..com3)
    ,input           ram_access_i    // CPU data access to main RAM taken (clears lastactive)
    ,input           int_access_i    // CPU access to the internal bus taken (clears lastactive)

    ,output          rd_done_o
    ,output          rd_go_o         // read strobe on the bus: the device is read now (end of the read delay)
    ,output          wr_free_o
    ,output          idle_o          // nothing pending, external bus idle
);

localparam M_IDLE = 2'd0, M_RD = 2'd1, M_WR = 2'd2;

localparam E_IDLE = 3'd0, E_WRITE_PREWAIT = 3'd1, E_WRITE = 3'd2, E_WRITE_WAIT = 3'd3,
           E_READ_NEXT = 3'd4, E_READ = 3'd5, E_READ_WAIT = 3'd6;

reg  [1:0]  main_q;
reg  [2:0]  ext_state;
reg  [5:0]  ext_waitcnt;
reg  [5:0]  ext_reccount;
reg         ext_recovered;
reg         ext_finished;
reg         ext_lastactive;
reg  [1:0]  ext_byteStep;

reg  [3:0]  m_sel;               // write mask of the access
reg  [1:0]  m_size;              // memorymux reqsize: 0 = 8, 1 = 16, 2 = 32 bit
reg  [13:0] m_ctrl;              // delay register (taken with the access)

reg  [3:0]  WDelay, RDelay;
reg         RecP, Hold, Float, PStrobe, width;
reg  [3:0]  wmask;

wire [3:0]  com0 = com_delay_i[ 3: 0];
wire [3:0]  com1 = com_delay_i[ 7: 4];
wire [3:0]  com2 = com_delay_i[11: 8];
wire [3:0]  com3 = com_delay_i[15:12];

wire [1:0]  sel_size_w = (start_sel_i == 4'hF) ? 2'd2 :
                         (start_sel_i == 4'h3 || start_sel_i == 4'hC) ? 2'd1 : 2'd0;

assign rd_done_o = (ext_state == E_READ) && ext_finished && (main_q == M_RD);
// The device is read in E_READ_NEXT of the last step (memorymux reads the bus there, after the read
// delay): a register that changes during the delay (e.g. the CD-ROM interrupt flags) is seen.
assign rd_go_o   = (ext_state == E_READ_NEXT) && (main_q == M_RD) &&
                   ((!width && ext_byteStep == 2'd3) || (!width && ext_byteStep == 2'd1 && m_size == 2'd1) ||
                    (!width && ext_byteStep == 2'd0 && m_size == 2'd0) || (width && (ext_byteStep == 2'd2 || m_size != 2'd2)));
assign wr_free_o = (main_q == M_WR) && (ext_state == E_IDLE);
assign idle_o    = (main_q == M_IDLE) && (ext_state == E_IDLE) && (ext_reccount == 6'd0);

reg [5:0] new_wait;

always @ (posedge clk_i)
if (rst_i)
begin
    main_q         <= M_IDLE;
    ext_state      <= E_IDLE;
    ext_waitcnt    <= 6'd0;
    ext_reccount   <= 6'd0;
    ext_recovered  <= 1'b0;
    ext_finished   <= 1'b0;
    ext_lastactive <= 1'b0;
    ext_byteStep   <= 2'd0;
    m_sel          <= 4'd0;
    m_size         <= 2'd0;
    m_ctrl         <= 14'd0;
end
else
begin
    //--------------------------------------------------------- memorymux main state
    if (start_i)
    begin
        main_q <= start_rd_i ? M_RD : M_WR;
        m_sel  <= start_sel_i;
        m_size <= sel_size_w;
        m_ctrl <= memctrl_i;
    end
    else if (wr_free_o)
        main_q <= M_IDLE;
    else if (rd_done_o)
    begin
        main_q         <= M_IDLE;
        ext_lastactive <= 1'b1;
    end

    if (ram_access_i || int_access_i)
        ext_lastactive <= 1'b0;

    //--------------------------------------------------------- external bus
    ext_recovered <= 1'b0;
    if (ext_reccount > 6'd0)
    begin
        ext_reccount  <= ext_reccount - 6'd1;
        ext_recovered <= 1'b1;
    end

    case (ext_state)
    E_IDLE:
    begin
        ext_finished <= 1'b0;
        ext_byteStep <= 2'd0;
        WDelay  <= m_ctrl[3:0];
        RDelay  <= m_ctrl[7:4];
        RecP    <= m_ctrl[8];
        Hold    <= m_ctrl[9];
        Float   <= m_ctrl[10];
        PStrobe <= m_ctrl[11];
        width   <= m_ctrl[12];
        wmask   <= m_sel;

        if (main_q == M_WR)
        begin
            ext_state <= E_WRITE;
            if (ext_reccount > 6'd1)
            begin
                ext_state   <= E_WRITE_PREWAIT;
                ext_waitcnt <= ext_reccount - 6'd1;
            end
            if (!m_ctrl[12] && m_sel[2:0] == 3'b000)      ext_byteStep <= 2'd3;
            else if (m_sel[1:0] == 2'b00)                  ext_byteStep <= 2'd2;
            else if (!m_ctrl[12] && !m_sel[0])             ext_byteStep <= 2'd1;
        end
        else if (main_q == M_RD && ext_reccount == 6'd0)
        begin
            new_wait = 6'd0;
            if (ext_lastactive && !ext_recovered) new_wait = 6'd1;
            new_wait = new_wait + {2'd0, m_ctrl[7:4]};
            if (m_ctrl[11] && com3 > m_ctrl[7:4]) new_wait = new_wait + {2'd0, com3} - {2'd0, m_ctrl[7:4]};
            ext_waitcnt <= new_wait;
            ext_state   <= (new_wait > 6'd0) ? E_READ_WAIT : E_READ_NEXT;
        end
    end

    // write
    E_WRITE_PREWAIT:
        if (ext_waitcnt > 6'd0) ext_waitcnt <= ext_waitcnt - 6'd1;
        else                    ext_state   <= E_WRITE;

    E_WRITE:
    begin
        ext_state <= E_WRITE_WAIT;
        new_wait = {2'd0, WDelay};
        if (PStrobe && com3 > WDelay) new_wait = new_wait + {2'd0, com3} - {2'd0, WDelay};
        if (Hold)                     new_wait = new_wait + {2'd0, com1};
        ext_waitcnt <= new_wait;

        if (!width && ext_byteStep == 2'd3)                              ext_finished <= 1'b1;
        else if (!width && ext_byteStep == 2'd1 && wmask[3:2] == 2'b00)  ext_finished <= 1'b1;
        else if (!width && ext_byteStep == 2'd0 && wmask[3:1] == 3'b000) ext_finished <= 1'b1;
        else if (width && (ext_byteStep == 2'd2 || !wmask[2]))           ext_finished <= 1'b1;

        if (RecP)
            ext_reccount <= PStrobe ? ({2'd0, com0} + {2'd0, WDelay}) : {2'd0, com0};
    end

    E_WRITE_WAIT:
        if (ext_waitcnt > 6'd0)
            ext_waitcnt <= ext_waitcnt - 6'd1;
        else if (ext_finished)
            ext_state <= E_IDLE;
        else
        begin
            if (RecP && com0 > 4'd1)
            begin
                ext_state   <= E_WRITE_PREWAIT;
                ext_waitcnt <= {2'd0, com0} - 6'd2;
            end
            else
                ext_state <= E_WRITE;
            ext_byteStep <= ext_byteStep + (width ? 2'd2 : 2'd1);
        end

    // read
    E_READ_NEXT:
    begin
        ext_state <= E_READ;
        if (!width && ext_byteStep == 2'd3)                          ext_finished <= 1'b1;
        else if (!width && ext_byteStep == 2'd1 && m_size == 2'd1)   ext_finished <= 1'b1;
        else if (!width && ext_byteStep == 2'd0 && m_size == 2'd0)   ext_finished <= 1'b1;
        else if (width && (ext_byteStep == 2'd2 || m_size != 2'd2))  ext_finished <= 1'b1;

        new_wait = 6'd0;
        if (RecP)  new_wait = new_wait + {2'd0, com0};
        if (Float) new_wait = new_wait + {2'd0, com2} + 6'd1;
        ext_reccount <= new_wait;
    end

    E_READ:
        if (ext_finished)
            ext_state <= E_IDLE;
        else
        begin
            new_wait = {2'd0, RDelay};
            if (RecP && com0 > 4'd0) new_wait = new_wait + {2'd0, com0} - 6'd1;
            if (PStrobe)
            begin
                if (!RecP)             new_wait = new_wait + {2'd0, com3};
                else if (com3 > com0)  new_wait = new_wait + {2'd0, com3} - {2'd0, com0};
            end
            if (Float)                 new_wait = new_wait + {2'd0, com2};
            if (RecP && Float)         new_wait = new_wait + 6'd1;
            ext_waitcnt  <= new_wait;
            ext_state    <= (new_wait > 6'd0) ? E_READ_WAIT : E_READ_NEXT;
            ext_byteStep <= ext_byteStep + (width ? 2'd2 : 2'd1);
        end

    E_READ_WAIT:
        if (ext_waitcnt > 6'd1) ext_waitcnt <= ext_waitcnt - 6'd1;
        else                    ext_state   <= E_READ_NEXT;

    default: ext_state <= E_IDLE;
    endcase
end

endmodule
