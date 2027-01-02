// Copyright 2026 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Author: Pei-Yu Lin, ETH Zürich

module local_accumulator #(
  parameter int unsigned AccWordWidth  = vme_pkg::VME_ACC_WORD_WIDTH,
  parameter int unsigned AccWordBytes  = AccWordWidth >> 3,
  parameter int unsigned AccMaskWidth  = AccWordBytes,
  parameter int unsigned AccDepth      = 4,
  parameter int unsigned AccAddrWidth  = $clog2(AccDepth),
  parameter int unsigned AccPorts      = 2,
  parameter int unsigned GroupAddrW    = AccDepth > AccPorts ? $clog2(AccDepth / AccPorts) : 1
) (
  input  logic                                    clk_i,
  input  logic                                    rst_ni,
  input  logic [AccDepth-1:0]                     clear_i,
  // MAC datapath.
  input  logic [AccWordWidth-1:0]                 mac_wdata_i,
  input  logic [AccMaskWidth-1:0]                 mac_wen_i,
  input  logic [AccAddrWidth-1:0]                 mac_waddr_i,
  input  logic [AccAddrWidth-1:0]                 mac_raddr_i,
  output logic [AccWordWidth-1:0]                 mac_rdata_o,
  // Mover.
  input  logic [AccPorts-1:0][AccWordWidth-1:0]   mover_wdata_i,
  input  logic [AccPorts-1:0][AccMaskWidth-1:0]   mover_wen_i,
  input  logic [GroupAddrW-1:0]                   mover_waddr_i,
  input  logic [AccDepth/AccPorts-1:0]            mover_rsel_i,
  output logic [AccPorts-1:0][AccWordWidth-1:0]   mover_rdata_o,
  // Tile LSU.
  input  logic [AccPorts-1:0][AccWordWidth-1:0]   tlsu_wdata_i,
  input  logic [AccPorts-1:0][AccMaskWidth-1:0]   tlsu_wen_i,
  input  logic [AccDepth/AccPorts-1:0]            tlsu_sel_i,
  output logic [AccPorts-1:0][AccWordWidth-1:0]   tlsu_rdata_o
);

  logic [AccDepth-1:0][AccWordWidth-1:0] acc_mem;
  logic [AccDepth-1:0] zero_q;

  // Low-phase latches hold the buses and word selects stable throughout
  // the high phase of the gated byte clocks. Store the inverted payload
  // so the write mux maps to an AND-OR-invert cell.
  logic [AccWordWidth-1:0] mac_data;
  logic [AccPorts-1:0][AccWordWidth-1:0] mover_data, tlsu_data;
  always_latch begin
    if (!clk_i) begin
      mac_data <= mac_wdata_i;
      mover_data <= mover_wdata_i;
      tlsu_data <= tlsu_wdata_i;
    end
  end

  // Each transfer accesses an aligned group. Port p only reaches words
  // p, p + AccPorts, ... . The MAC can access any individual word.
  // Decode each read address once per word. Fold the lazy-clear bit
  // into the select so cleared words never drive the read buses.
  always_comb begin : read_words
    mac_rdata_o = '0;
    mover_rdata_o = '0;
    tlsu_rdata_o = '0;
    for (int unsigned word = 0; word < AccDepth; word++) begin
      if (!zero_q[word] && mac_raddr_i == word)
        mac_rdata_o |= ~acc_mem[word];
      if (!zero_q[word] && mover_rsel_i[word / AccPorts])
        mover_rdata_o[word % AccPorts] |= ~acc_mem[word];
      if (!zero_q[word] && tlsu_sel_i[word / AccPorts])
        tlsu_rdata_o[word % AccPorts] |= ~acc_mem[word];
    end
  end

  // A transfer addresses one group. Keep the byte clocks of every
  // other group idle unless the MAC writes one of its words.
  logic [AccDepth/AccPorts-1:0] group_clk;
  for (genvar g = 0; g < AccDepth/AccPorts; g++) begin : gen_write_gate
    logic mac_hit, mover_hit, tlsu_hit;
    assign mac_hit = (|mac_wen_i) && mac_waddr_i / AccPorts == g;
    assign mover_hit = (|mover_wen_i) && mover_waddr_i == g;
    assign tlsu_hit = (|tlsu_wen_i) && tlsu_sel_i[g];
    tc_clk_gating i_group_gate (
      .clk_i,
      .en_i      (mac_hit || mover_hit || tlsu_hit),
      .test_en_i (1'b0),
      .clk_o     (group_clk[g])
    );
  end

  for (genvar word = 0; word < AccDepth; word++) begin : gen_word
    localparam int unsigned Port  = word % AccPorts;
    localparam int unsigned Group = word / AccPorts;

    logic mac_write, mover_write, tlsu_write;
    assign mac_write = (mac_waddr_i == word) && (|mac_wen_i);
    assign mover_write = (mover_waddr_i == Group) && (|mover_wen_i[Port]);
    assign tlsu_write = tlsu_sel_i[Group] && (|tlsu_wen_i[Port]);

    // Clear only the metadata. All producers zero-fill disabled bytes,
    // so the first write can replace the whole word after VTZERO.
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni)
        zero_q[word] <= 1'b1;
      else if (clear_i[word] || mac_write || mover_write || tlsu_write)
        zero_q[word] <= clear_i[word];
    end

    // Each physical word belongs to one raw tile. The controller
    // excludes simultaneous writers to that tile. Select the payload
    // once per word and use the byte mask only for the storage clocks.
    logic [AccWordWidth-1:0] data;
    logic [AccMaskWidth-1:0] write_mask;
`ifndef SYNTHESIS
    always @(posedge clk_i) begin
      if (rst_ni) begin
        assert ($onehot0({mac_write, mover_write, tlsu_write}))
          else $fatal(1, "Competing accumulator writers at word %0d", word);
      end
    end
`endif
    logic sel_mac, sel_mover, sel_tlsu;
    always_latch begin
      if (!clk_i) begin
        sel_mac   <= mac_write;
        sel_mover <= mover_write;
        sel_tlsu  <= tlsu_write;
      end
    end
    assign data = ~(({AccWordWidth{sel_tlsu}} & tlsu_data[Port]) |
                    ({AccWordWidth{sel_mover}} & mover_data[Port]) |
                    ({AccWordWidth{sel_mac}} & mac_data));
    assign write_mask = ({AccMaskWidth{tlsu_write}} & tlsu_wen_i[Port]) |
                        ({AccMaskWidth{mover_write}} & mover_wen_i[Port]) |
                        ({AccMaskWidth{mac_write}} & mac_wen_i);
    for (genvar b = 0; b < AccMaskWidth; b++) begin : gen_byte
      // Gate the eight state bits together. The gate holds the byte
      // through idle cycles without a feedback mux on each data bit.
      logic byte_clk;
      tc_clk_gating i_byte_gate (
        .clk_i     (group_clk[Group]),
        .en_i      (write_mask[b] || (zero_q[word] && (mac_write || mover_write || tlsu_write))),
        .test_en_i (1'b0),
        .clk_o     (byte_clk)
      );
      always_latch
        if (byte_clk)
          acc_mem[word][(b << 3) +: 8] <= data[(b << 3) +: 8];
    end
  end

  if ((AccDepth == 0) || ((AccDepth & (AccDepth-1)) != 0))
    $error("[local_accumulator] AccDepth must be power of 2.");
  if ((AccPorts == 0) || ((AccPorts & (AccPorts-1)) != 0) || (AccPorts > AccDepth))
    $error("[local_accumulator] AccPorts must be a power of two no greater than AccDepth.");
  if (AccWordBytes != (AccWordWidth >> 3))
    $error("[local_accumulator] AccWordBytes must match AccWordWidth.");
  if (AccMaskWidth != AccWordBytes)
    $error("[local_accumulator] AccMaskWidth must provide one enable per byte.");

endmodule : local_accumulator
