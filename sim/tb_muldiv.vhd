library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_muldiv is end;
architecture test of tb_muldiv is
  signal clk:std_logic:='0';signal resetn,qv,qr:std_logic:='0';
  signal op:std_logic_vector(2 downto 0):="000";
  signal a,b,result:word_t:=(others=>'0');
begin
  clk<=not clk after 5 ns;
  dut:entity work.rv32_muldiv port map(clk,resetn,qv,op,a,b,qr,result);
  process
    file vectors:text open read_mode is "muldiv.txt";
    variable l:line;variable oa:std_logic_vector(7 downto 0);variable va,vb,expect:word_t;
    variable cycles,checks:natural:=0;
    procedure test(code:std_logic_vector(2 downto 0);aa,bb,ee:word_t) is
    begin
      wait until falling_edge(clk);op<=code;a<=aa;b<=bb;qv<='1';cycles:=0;
      loop
        wait until rising_edge(clk);cycles:=cycles+1;
        assert cycles<=35 report "M unit did not complete" severity failure;
        exit when qr='1';
      end loop;
      assert result=ee report "M result op="&to_hstring(code)&" a="&to_hstring(aa)&" b="&to_hstring(bb)&" got="&to_hstring(result)&" expected="&to_hstring(ee) severity failure;
      qv<='0';checks:=checks+1;wait until falling_edge(clk);
    end;
  begin
    wait until falling_edge(clk);resetn<='1';
    while not endfile(vectors) loop
      readline(vectors,l);hread(l,oa);hread(l,va);hread(l,vb);hread(l,expect);
      test(oa(2 downto 0),va,vb,expect);
    end loop;
    -- Reset aborts a long operation and does not leak an old response.
    wait until falling_edge(clk);qv<='1';op<="000";a<=x"12345678";b<=x"87654321";
    for n in 0 to 5 loop wait until rising_edge(clk);end loop;
    wait until falling_edge(clk);resetn<='0';qv<='0';
    wait until rising_edge(clk);wait until falling_edge(clk);assert qr='0' severity failure;resetn<='1';
    test("100",x"fffffff9",x"00000003",x"fffffffe");
    report "MULDIV_PASS checks="&integer'image(checks);finish;
  end process;
end architecture;
