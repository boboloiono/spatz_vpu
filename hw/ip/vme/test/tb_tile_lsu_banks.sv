// Copyright 2026 ETH Zurich and University of Bologna.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Author: Pei-Yu Lin, ETH Zürich

module tb_tile_lsu_banks;
  timeunit 1ns;
  timeprecision 1ps;
  import vme_pkg::*;

  logic clk, rst_n, issue, ready, done, grant;
  logic reading, writing, column;
  logic [VME_NR_LOGICAL_TILES/2-1:0] bank;
  logic [VME_NR_MEM_PORTS-1:0] mem_valid, mem_rsp;
  lsu_req_t cmd;
  tile_read_req_t coord;

  initial clk = 0;
  always #5ns clk = !clk;
  always_ff @(posedge clk) mem_rsp <= mem_valid;

  tile_lsu dut (
    .clk_i                (clk),
    .rst_ni               (rst_n),
    .req_i                (cmd),
    .req_valid_i          (issue),
    .req_ready_o          (ready),
    .rsp_o                (),
    .rsp_valid_o          (done),
    .rsp_ready_i          (1'b1),
    .mem_finished_o       (),
    .mem_store_finished_o (),
    .mem_req_o            (),
    .mem_req_valid_o      (mem_valid),
    .mem_req_ready_i      ('1),
    .mem_rsp_i            ('0),
    .mem_rsp_valid_i      (mem_rsp),
    .tile_wvalid_o        (writing),
    .tile_w_req_o         (),
    .tile_wready_i        (grant),
    .tile_rvalid_o        (reading),
    .tile_r_req_o         (coord),
    .tile_column_o        (column),
    .tile_group_o         (bank),
    .tile_rdata_i         ('0),
    .tile_rready_i        (grant)
  );

  initial begin
    int cases;
    cmd = '0;
    issue = 0;
    grant = 0;
    rst_n = 0;
    repeat (3) @(negedge clk);
    rst_n = 1;
    for (int tile = 0; tile < 16; tile++)
      for (int width = 0; width < 3; width++)
        for (int row = 0; row < 2; row++)
          for (int count = 0; count <= 16; count++)
            for (int load = 0; load < 2; load++) begin
              int pos, stalls;
              while (!ready) @(negedge clk);
              cmd.slice.tile_id = mt_t'(tile);
              cmd.slice.tew = vew_e'(width);
              cmd.slice.is_row = row[0];
              cmd.slice.index = tile_dim_t'(count + tile);
              cmd.elems = tile_count_t'(count);
              cmd.load = load[0];
              issue = 1;
              @(negedge clk);
              issue = 0;
              pos = 0;
              stalls = 0;
              while (!done) begin
                if (reading || writing) begin
                  int expected;
                  tile_dim_t index;
                  index = row[0] ? cmd.slice.index : tile_dim_t'(load ? pos : pos * 8);
                  expected = 2 * (tile / 4) + (width == 2 ? index[3] : tile[1]);
                  assert (column === !row[0] && bank === (8'b1 << expected) && coord.row === index &&
                          writing === load[0] && reading === !load[0])
                    else $fatal(1, "Bad LSU selection at command %0d, row %0d", cases, index);
                  // Stall both sides of the TEW32 bank boundary.
                  grant = stalls == 4;
                  if (grant) begin
                    pos++;
                    stalls = 0;
                  end else stalls++;
                end
                @(negedge clk);
              end
              assert (pos == (count == 0 ? 0 : row[0] ? 1 : load ? count :
                              (width == 2 && count > 8 ? 2 : 1)))
                else $fatal(1, "Unexpected transfer count at command %0d", cases);
              cases++;
              @(negedge clk);
            end
    $display("[PASS] %0d stalled bank transfers", cases);
    $finish;
  end

  initial #5ms $fatal(1, "Tile LSU timeout");
endmodule
