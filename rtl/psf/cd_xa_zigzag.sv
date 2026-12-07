// Verilog rewrite of PSX_MiSTer rtl/cd_xa_zigzag.vhd (Robert Peip, GPLv2).

module cd_xa_zigzag (
   input  logic               clk1x,
   input  logic        [7:0]  addr,
   output logic signed [15:0] data
);

   // only 7 * 29 used
   always_ff @(posedge clk1x) begin
      case (addr)
         8'd0  : data <= 16'h0000;  8'd1  : data <= 16'h0000;  8'd2  : data <= 16'h0000;  8'd3  : data <= 16'h0000;
         8'd4  : data <= 16'h0000;  8'd5  : data <= 16'hfffe;  8'd6  : data <= 16'h000a;  8'd7  : data <= 16'hffde;
         8'd8  : data <= 16'h0041;  8'd9  : data <= 16'hffac;  8'd10 : data <= 16'h0034;  8'd11 : data <= 16'h0009;
         8'd12 : data <= 16'hfef6;  8'd13 : data <= 16'h0400;  8'd14 : data <= 16'hf588;  8'd15 : data <= 16'h234c;
         8'd16 : data <= 16'h6794;  8'd17 : data <= 16'he880;  8'd18 : data <= 16'h0bcd;  8'd19 : data <= 16'hf9dd;
         8'd20 : data <= 16'h0350;  8'd21 : data <= 16'hfe93;  8'd22 : data <= 16'h006b;  8'd23 : data <= 16'h000a;
         8'd24 : data <= 16'hfff0;  8'd25 : data <= 16'h0011;  8'd26 : data <= 16'hfff8;  8'd27 : data <= 16'h0003;
         8'd28 : data <= 16'hffff;  8'd29 : data <= 16'h0000;  8'd30 : data <= 16'h0000;  8'd31 : data <= 16'h0000;
         8'd32 : data <= 16'h0000;  8'd33 : data <= 16'h0000;  8'd34 : data <= 16'h0000;  8'd35 : data <= 16'hfffe;
         8'd36 : data <= 16'h0000;  8'd37 : data <= 16'h0003;  8'd38 : data <= 16'hffed;  8'd39 : data <= 16'h003c;
         8'd40 : data <= 16'hffb5;  8'd41 : data <= 16'h00a2;  8'd42 : data <= 16'hff1d;  8'd43 : data <= 16'h0132;
         8'd44 : data <= 16'hffbd;  8'd45 : data <= 16'hfd99;  8'd46 : data <= 16'h0c9d;  8'd47 : data <= 16'h74bb;
         8'd48 : data <= 16'hee4c;  8'd49 : data <= 16'h09b8;  8'd50 : data <= 16'hfa41;  8'd51 : data <= 16'h0372;
         8'd52 : data <= 16'hfe58;  8'd53 : data <= 16'h00a6;  8'd54 : data <= 16'hffe5;  8'd55 : data <= 16'h0005;
         8'd56 : data <= 16'h0006;  8'd57 : data <= 16'hfff8;  8'd58 : data <= 16'h0003;  8'd59 : data <= 16'hffff;
         8'd60 : data <= 16'h0000;  8'd61 : data <= 16'h0000;  8'd62 : data <= 16'h0000;  8'd63 : data <= 16'h0000;
         8'd64 : data <= 16'h0000;  8'd65 : data <= 16'h0000;  8'd66 : data <= 16'hffff;  8'd67 : data <= 16'h0003;
         8'd68 : data <= 16'hfffe;  8'd69 : data <= 16'hfffb;  8'd70 : data <= 16'h001f;  8'd71 : data <= 16'hffb6;
         8'd72 : data <= 16'h00b3;  8'd73 : data <= 16'hfe6e;  8'd74 : data <= 16'h02b1;  8'd75 : data <= 16'hfc62;
         8'd76 : data <= 16'h04f8;  8'd77 : data <= 16'hfa5a;  8'd78 : data <= 16'h7939;  8'd79 : data <= 16'hfa5a;
         8'd80 : data <= 16'h04f8;  8'd81 : data <= 16'hfc62;  8'd82 : data <= 16'h02b1;  8'd83 : data <= 16'hfe6e;
         8'd84 : data <= 16'h00b3;  8'd85 : data <= 16'hffb6;  8'd86 : data <= 16'h001f;  8'd87 : data <= 16'hfffb;
         8'd88 : data <= 16'hfffe;  8'd89 : data <= 16'h0003;  8'd90 : data <= 16'hffff;  8'd91 : data <= 16'h0000;
         8'd92 : data <= 16'h0000;  8'd93 : data <= 16'h0000;  8'd94 : data <= 16'h0000;  8'd95 : data <= 16'h0000;
         8'd96 : data <= 16'h0000;  8'd97 : data <= 16'hffff;  8'd98 : data <= 16'h0003;  8'd99 : data <= 16'hfff8;
         8'd100: data <= 16'h0006;  8'd101: data <= 16'h0005;  8'd102: data <= 16'hffe5;  8'd103: data <= 16'h00a6;
         8'd104: data <= 16'hfe58;  8'd105: data <= 16'h0372;  8'd106: data <= 16'hfa41;  8'd107: data <= 16'h09b8;
         8'd108: data <= 16'hee4c;  8'd109: data <= 16'h74bb;  8'd110: data <= 16'h0c9d;  8'd111: data <= 16'hfd99;
         8'd112: data <= 16'hffbd;  8'd113: data <= 16'h0132;  8'd114: data <= 16'hff1d;  8'd115: data <= 16'h00a2;
         8'd116: data <= 16'hffb5;  8'd117: data <= 16'h003c;  8'd118: data <= 16'hffed;  8'd119: data <= 16'h0003;
         8'd120: data <= 16'h0000;  8'd121: data <= 16'hfffe;  8'd122: data <= 16'h0000;  8'd123: data <= 16'h0000;
         8'd124: data <= 16'h0000;  8'd125: data <= 16'h0000;  8'd126: data <= 16'h0000;  8'd127: data <= 16'h0000;
         8'd128: data <= 16'hffff;  8'd129: data <= 16'h0003;  8'd130: data <= 16'hfff8;  8'd131: data <= 16'h0011;
         8'd132: data <= 16'hfff0;  8'd133: data <= 16'h000a;  8'd134: data <= 16'h006b;  8'd135: data <= 16'hfe93;
         8'd136: data <= 16'h0350;  8'd137: data <= 16'hf9dd;  8'd138: data <= 16'h0bcd;  8'd139: data <= 16'he880;
         8'd140: data <= 16'h6794;  8'd141: data <= 16'h234c;  8'd142: data <= 16'hf588;  8'd143: data <= 16'h0400;
         8'd144: data <= 16'hfef6;  8'd145: data <= 16'h0009;  8'd146: data <= 16'h0034;  8'd147: data <= 16'hffac;
         8'd148: data <= 16'h0041;  8'd149: data <= 16'hffde;  8'd150: data <= 16'h000a;  8'd151: data <= 16'hffff;
         8'd152: data <= 16'h0000;  8'd153: data <= 16'h0001;  8'd154: data <= 16'h0000;  8'd155: data <= 16'h0000;
         8'd156: data <= 16'h0000;  8'd157: data <= 16'h0000;  8'd158: data <= 16'h0000;  8'd159: data <= 16'h0000;
         8'd160: data <= 16'h0002;  8'd161: data <= 16'hfff8;  8'd162: data <= 16'h0010;  8'd163: data <= 16'hffdd;
         8'd164: data <= 16'h002b;  8'd165: data <= 16'h001a;  8'd166: data <= 16'hff15;  8'd167: data <= 16'h027b;
         8'd168: data <= 16'hfab8;  8'd169: data <= 16'h0afa;  8'd170: data <= 16'he906;  8'd171: data <= 16'h53e0;
         8'd172: data <= 16'h3c07;  8'd173: data <= 16'hedb7;  8'd174: data <= 16'h080e;  8'd175: data <= 16'hfcb9;
         8'd176: data <= 16'h015b;  8'd177: data <= 16'hffbc;  8'd178: data <= 16'hffe9;  8'd179: data <= 16'h0046;
         8'd180: data <= 16'hffdd;  8'd181: data <= 16'h0011;  8'd182: data <= 16'hfffb;  8'd183: data <= 16'h0000;
         8'd184: data <= 16'h0000;  8'd185: data <= 16'h0000;  8'd186: data <= 16'h0000;  8'd187: data <= 16'h0000;
         8'd188: data <= 16'h0000;  8'd189: data <= 16'h0000;  8'd190: data <= 16'h0000;  8'd191: data <= 16'h0000;
         8'd192: data <= 16'hfffb;  8'd193: data <= 16'h0011;  8'd194: data <= 16'hffdd;  8'd195: data <= 16'h0046;
         8'd196: data <= 16'hffe9;  8'd197: data <= 16'hffbc;  8'd198: data <= 16'h015b;  8'd199: data <= 16'hfcb9;
         8'd200: data <= 16'h080e;  8'd201: data <= 16'hedb7;  8'd202: data <= 16'h3c07;  8'd203: data <= 16'h53e0;
         8'd204: data <= 16'he906;  8'd205: data <= 16'h0afa;  8'd206: data <= 16'hfab8;  8'd207: data <= 16'h027b;
         8'd208: data <= 16'hff15;  8'd209: data <= 16'h001a;  8'd210: data <= 16'h002b;  8'd211: data <= 16'hffdd;
         8'd212: data <= 16'h0010;  8'd213: data <= 16'hfff8;  8'd214: data <= 16'h0002;  8'd215: data <= 16'h0000;
         8'd216: data <= 16'h0000;  8'd217: data <= 16'h0000;  8'd218: data <= 16'h0000;  8'd219: data <= 16'h0000;
         8'd220: data <= 16'h0000;  8'd221: data <= 16'h0000;  8'd222: data <= 16'h0000;  8'd223: data <= 16'h0000;
         8'd224: data <= 16'h0000;  8'd225: data <= 16'h0000;  8'd226: data <= 16'h0000;  8'd227: data <= 16'h0000;
         8'd228: data <= 16'h0000;  8'd229: data <= 16'h0000;  8'd230: data <= 16'h0000;  8'd231: data <= 16'h0000;
         8'd232: data <= 16'h0000;  8'd233: data <= 16'h0000;  8'd234: data <= 16'h0000;  8'd235: data <= 16'h0000;
         8'd236: data <= 16'h0000;  8'd237: data <= 16'h0000;  8'd238: data <= 16'h0000;  8'd239: data <= 16'h0000;
         8'd240: data <= 16'h0000;  8'd241: data <= 16'h0000;  8'd242: data <= 16'h0000;  8'd243: data <= 16'h0000;
         8'd244: data <= 16'h0000;  8'd245: data <= 16'h0000;  8'd246: data <= 16'h0000;  8'd247: data <= 16'h0000;
         8'd248: data <= 16'h0000;  8'd249: data <= 16'h0000;  8'd250: data <= 16'h0000;  8'd251: data <= 16'h0000;
         8'd252: data <= 16'h0000;  8'd253: data <= 16'h0000;  8'd254: data <= 16'h0000;  8'd255: data <= 16'h0000;
      endcase
   end

endmodule
