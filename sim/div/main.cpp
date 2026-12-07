#include "Vtb.h"
#include "verilated.h"
int main(int a,char**v){Verilated::commandArgs(a,v);Vtb t; for(int i=0;i<500000 && !Verilated::gotFinish();i++){t.clk=0;t.eval();t.clk=1;t.eval();} return 0;}
