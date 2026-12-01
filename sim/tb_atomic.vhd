library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_atomic is end;
architecture test of tb_atomic is
  signal clk:std_logic:='0';signal resetn,inv,qv,qr,qe,mv,mw,mr,me,read_error,write_error:std_logic:='0';
  signal op:std_logic_vector(4 downto 0):=(others=>'0');
  signal qa,qd,rd,ma,md,mb,expected_write:word_t:=(others=>'0');
  signal ticks,reads,writes:natural:=0;
  type memory_t is array(0 to 7) of word_t;
  signal memory:memory_t:=(others=>x"a5a55a5a");
begin
  clk<=not clk after 5 ns;
  dut:entity work.rv32_atomic port map(clk,resetn,inv,qv,op,qa,qd,qr,rd,qe,mv,mw,ma,md,mr,mb,me);
  mr<=mv when ticks mod 4=1 else '0';me<=write_error when mw='1' else read_error;
  mb<=memory(to_integer(unsigned(ma(4 downto 2))));
  process(clk)
    variable held:boolean:=false;variable pa,pd:word_t;variable pw:std_logic;
  begin
    if rising_edge(clk) then
      ticks<=ticks+1;
      if resetn='0' then held:=false;
      else
        if held then assert mv='1' and ma=pa and md=pd and mw=pw report "atomic lower bus unstable" severity failure;end if;
        held:=mv='1' and mr='0';pa:=ma;pd:=md;pw:=mw;
        if mv='1' and mr='1' then
          if mw='1' then
            writes<=writes+1;
            assert md=expected_write report "atomic write computation mismatch" severity failure;
            if me='0' then memory(to_integer(unsigned(ma(4 downto 2))))<=md;end if;
          else reads<=reads+1;end if;
        end if;
      end if;
    end if;
  end process;
  process
    file vectors:text open read_mode is "atomic.txt";
    variable l:line;variable opcode,invalidate_before,re,we,error,nr,nw:std_logic_vector(7 downto 0);
    variable a,v,expect,write_value,final_value:word_t;
    variable start_reads,start_writes,checks,cycles:natural:=0;
  begin
    wait until falling_edge(clk);resetn<='1';
    while not endfile(vectors) loop
      readline(vectors,l);hread(l,opcode);hread(l,a);hread(l,v);hread(l,invalidate_before);
      hread(l,re);hread(l,we);hread(l,expect);hread(l,error);hread(l,nr);hread(l,nw);hread(l,write_value);hread(l,final_value);
      if invalidate_before(0)='1' then
        wait until falling_edge(clk);inv<='1';wait until rising_edge(clk);wait until falling_edge(clk);inv<='0';
      end if;
      wait until falling_edge(clk);op<=opcode(4 downto 0);qa<=a;qd<=v;qv<='1';
      read_error<=re(0);write_error<=we(0);expected_write<=write_value;
      start_reads:=reads;start_writes:=writes;cycles:=0;
      loop wait until rising_edge(clk);cycles:=cycles+1;assert cycles<30 report "atomic timeout" severity failure;exit when qr='1';end loop;
      assert qe=error(0) report "atomic error propagation mismatch" severity failure;
      if error(0)='0' then assert rd=expect report "atomic result mismatch op="&to_hstring(opcode)&" got="&to_hstring(rd)&" expected="&to_hstring(expect) severity failure;end if;
      assert reads=start_reads+to_integer(unsigned(nr)) and writes=start_writes+to_integer(unsigned(nw))
        report "atomic transaction count mismatch" severity failure;
      assert memory(to_integer(unsigned(a(4 downto 2))))=final_value report "atomic memory side effect mismatch" severity failure;
      qv<='0';checks:=checks+1;wait until falling_edge(clk);
    end loop;
    -- Invalidation in the SC's own accept cycle: the SC must fail, unwritten.
    for same_cycle in 0 to 1 loop
      wait until falling_edge(clk);op<="00010";qa<=x"00000008";qd<=x"00000000";qv<='1';
      read_error<='0';write_error<='0';
      loop wait until rising_edge(clk);exit when qr='1';end loop;
      qv<='0';wait until falling_edge(clk);
      start_writes:=writes;
      op<="00011";qd<=x"5a5a5a5a";qv<='1';expected_write<=x"5a5a5a5a";
      if same_cycle=1 then inv<='1';end if;
      wait until rising_edge(clk);wait until falling_edge(clk);inv<='0';
      cycles:=0;
      while qr/='1' loop wait until rising_edge(clk);cycles:=cycles+1;assert cycles<30 report "SC timeout" severity failure;end loop;
      if same_cycle=1 then
        assert rd=x"00000001" and writes=start_writes report "SC succeeded across a same-cycle invalidation" severity failure;
      else
        assert rd=x"00000000" and writes=start_writes+1 report "control SC failed" severity failure;
      end if;
      wait until falling_edge(clk);qv<='0';checks:=checks+1;
    end loop;
    report "ATOMIC_PASS checks="&integer'image(checks)&" reads="&integer'image(reads)&" writes="&integer'image(writes);finish;
  end process;
end architecture;
