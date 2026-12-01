library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_predictor is end;
architecture test of tb_predictor is
  signal clk:std_logic:='0';signal resetn,inv,tv,tt,tc,pt,disabled_taken:std_logic:='0';
  signal lp,tp,tgt,out_target,disabled_target:word_t:=(others=>'0');
begin
  clk<=not clk after 5 ns;
  dut:entity work.rv32_predictor generic map(INDEX_BITS=>2)
    port map(clk,resetn,inv,lp,pt,out_target,tv,tp,tgt,tt,tc);
  disabled:entity work.rv32_predictor generic map(ENABLE=>false,INDEX_BITS=>2)
    port map(clk,resetn,inv,lp,disabled_taken,disabled_target,tv,tp,tgt,tt,tc);
  process
    variable checks:natural:=0;
    procedure check(taken:std_logic;target:word_t) is
    begin
      wait for 1 ns;assert pt=taken and out_target=target report "predictor lookup mismatch" severity failure;
      assert disabled_taken='0' and disabled_target=add(lp,x"00000004") report "disabled predictor changed flow" severity failure;
      checks:=checks+1;
    end;
    procedure train(pc,target:word_t;taken,cond:std_logic) is
    begin
      wait until falling_edge(clk);tv<='1';tp<=pc;tgt<=target;tt<=taken;tc<=cond;
      wait until rising_edge(clk);wait for 1 ns;tv<='0';
    end;
  begin
    wait until rising_edge(clk);wait until falling_edge(clk);resetn<='1';lp<=x"00000100";
    check('0',x"00000104");
    train(x"00000100",x"00000080",'0','1');check('0',x"00000104"); -- 01
    train(x"00000100",x"00000080",'1','1');check('1',x"00000080"); -- 10
    train(x"00000100",x"00000080",'1','1');check('1',x"00000080"); -- 11
    for n in 1 to 4 loop train(x"00000100",x"00000080",'1','1');check('1',x"00000080");end loop;
    train(x"00000100",x"00000080",'0','1');check('1',x"00000080"); -- 10
    train(x"00000100",x"00000080",'0','1');check('0',x"00000104"); -- 01
    for n in 1 to 4 loop train(x"00000100",x"00000080",'0','1');check('0',x"00000104");end loop;
    -- Same index, different full tag, must evict rather than share direction state.
    train(x"00000110",x"00000200",'1','0');check('0',x"00000104");
    lp<=x"00000110";check('1',x"00000200");
    train(x"00000110",x"00000300",'1','0');check('1',x"00000300");
    -- Independent index survives replacement; target writes require train_valid.
    train(x"00000114",x"00000400",'1','1');lp<=x"00000110";check('1',x"00000300");
    wait until falling_edge(clk);tp<=x"00000110";tgt<=x"deadbeef";tv<='0';
    wait until rising_edge(clk);check('1',x"00000300");
    wait until falling_edge(clk);inv<='1';
    wait until rising_edge(clk);wait for 1 ns;inv<='0';check('0',x"00000114");
    lp<=x"00000114";check('0',x"00000118");
    report "PREDICTOR_PASS checks="&integer'image(checks);finish;
  end process;
end architecture;
