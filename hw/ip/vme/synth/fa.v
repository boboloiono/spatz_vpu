(* techmap_celltype = "$fa" *)
module _80_fa (A,B,C,X,Y);
parameter WIDTH=1;
parameter [WIDTH-1:0] _TECHMAP_CONSTMSK_A_=0, _TECHMAP_CONSTMSK_B_=0, _TECHMAP_CONSTMSK_C_=0;
parameter [WIDTH-1:0] _TECHMAP_CONSTVAL_A_=0, _TECHMAP_CONSTVAL_B_=0, _TECHMAP_CONSTVAL_C_=0;
input [WIDTH-1:0] A,B,C;
output [WIDTH-1:0] X,Y;
genvar i; for(i=0;i<WIDTH;i=i+1) begin
 if(_TECHMAP_CONSTMSK_A_[i] || _TECHMAP_CONSTMSK_B_[i] || _TECHMAP_CONSTMSK_C_[i])
   begin assign X[i]=(A[i]&B[i])|(A[i]&C[i])|(B[i]&C[i]); assign Y[i]=A[i]^B[i]^C[i]; end
 else FA_X1 f(.A(A[i]),.B(B[i]),.CI(C[i]),.CO(X[i]),.S(Y[i]));
end
endmodule
