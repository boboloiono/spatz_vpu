module tc_clk_gating(input clk_i, en_i, test_en_i, output clk_o);
CLKGATETST_X1 gate (.CK(clk_i),.E(en_i),.SE(test_en_i),.GCK(clk_o));
endmodule
