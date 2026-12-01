library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_cache is end;
architecture test of tb_cache is
  signal clk:std_logic:='0';signal resetn,inv,qv,qw,qr,qe,mv,mw,mr,me:std_logic:='0';
  signal qa,qd,rd,ma,md,mb,qh:word_t:=(others=>'0');
  signal qs,ms:std_logic_vector(3 downto 0):="0000";
  signal hits,misses:std_logic_vector(63 downto 0);
  signal transactions:natural:=0;signal inject_error:std_logic:='0';signal ticks:natural:=0;
  type memory_t is array(0 to 255) of word_t;
  signal memory:memory_t:=(others=>x"a5a55a5a");
begin
  clk<=not clk after 5 ns;
  dut:entity work.rv32_cache generic map(INDEX_BITS=>1,LINE_BITS=>2)
    port map(clk,resetn,inv,qv,qw,qa,qd,qs,qr,rd,qe,mv,mw,ma,md,ms,mr,mb,me,hits,misses,open,qh);
  mr<=mv when ticks mod 3=0 else '0';me<=inject_error;
  mb<=memory(to_integer(unsigned(ma(9 downto 2))));
  process(clk)
    variable held:boolean:=false;variable pa,pd:word_t;variable ps:std_logic_vector(3 downto 0);variable pw:std_logic;
  begin
    if rising_edge(clk) then
      ticks<=ticks+1;
      if held then assert mv='1' and ma=pa and md=pd and ms=ps and mw=pw report "cache lower request unstable" severity failure;end if;
      held:=mv='1' and mr='0';pa:=ma;pd:=md;ps:=ms;pw:=mw;
      if resetn='1' and mv='1' and mr='1' then
        transactions<=transactions+1;
        if mw='1' and me='0' then
          for k in 0 to 3 loop if ms(k)='1' then memory(to_integer(unsigned(ma(9 downto 2))))(8*k+7 downto 8*k)<=md(8*k+7 downto 8*k);end if;end loop;
        end if;
      end if;
    end if;
  end process;
  process
    variable checks:natural:=0;variable start_count:natural;
    variable golden:memory_t:=(others=>x"a5a55a5a");
    variable random:unsigned(31 downto 0):=x"16aceb79";
    variable nword:natural;variable wa,wv:word_t;variable mask:std_logic_vector(3 downto 0);
    variable latency:natural;
    -- A hinted access names its address one cycle before presenting it, as the
    -- core does; an unhinted access leaves the hint on an unrelated word.
    procedure access_word(address:word_t;write_en:std_logic;value:word_t;strobe:std_logic_vector(3 downto 0);expect:word_t;err:std_logic:='0';hinted:boolean:=false) is
    begin
      wait until falling_edge(clk);
      if hinted then qh<=address;else qh<=not address;end if;
      wait until falling_edge(clk);qv<='1';qw<=write_en;qa<=address;qd<=value;qs<=strobe;latency:=0;
      loop wait until rising_edge(clk);latency:=latency+1;exit when qr='1';end loop;
      assert qe=err report "cache error response mismatch" severity failure;
      if write_en='0' and err='0' then assert rd=expect report "cache read mismatch "&to_hstring(address)&" got "&to_hstring(rd) severity failure;end if;
      qv<='0';checks:=checks+1;wait until falling_edge(clk);
    end;
    procedure flush is
    begin wait until falling_edge(clk);inv<='1';wait until rising_edge(clk);wait until falling_edge(clk);inv<='0';end;
  begin
    wait until falling_edge(clk);resetn<='1';
    start_count:=transactions;access_word(x"08000004",'0',x"00000000","0000",x"a5a55a5a");
    assert transactions=start_count+4 report "miss did not fill entire line" severity failure;
    start_count:=transactions;access_word(x"0800000c",'0',x"00000000","0000",x"a5a55a5a");
    assert transactions=start_count report "read hit reached memory" severity failure;
    access_word(x"08000004",'1',x"12345678","0101",x"00000000");
    start_count:=transactions;access_word(x"08000004",'0',x"00000000","0000",x"a5345a78");
    assert transactions=start_count report "write hit lost line" severity failure;
    access_word(x"08000024",'0',x"00000000","0000",x"a5a55a5a"); -- same index eviction
    start_count:=transactions;access_word(x"08000004",'0',x"00000000","0000",x"a5345a78");
    assert transactions=start_count+4 report "eviction did not miss" severity failure;
    flush;
    start_count:=transactions;access_word(x"08000040",'1',x"deadbeef","1111",x"00000000");
    assert transactions=start_count+1 report "write miss allocated" severity failure;
    start_count:=transactions;access_word(x"08000040",'0',x"00000000","0000",x"deadbeef");
    assert transactions=start_count+4 report "no-write-allocate policy violated" severity failure;
    -- MMIO is uncached and never causes a line fill.
    start_count:=transactions;
    access_word(x"10000080",'0',x"00000000","0000",x"a5a55a5a");
    access_word(x"10000080",'0',x"00000000","0000",x"a5a55a5a");
    assert transactions=start_count+2 report "MMIO cached or prefetched" severity failure;
    flush;inject_error<='1';access_word(x"08000000",'0',x"00000000","0000",x"00000000",'1');inject_error<='0';
    start_count:=transactions;access_word(x"08000000",'0',x"00000000","0000",x"a5a55a5a");
    assert transactions=start_count+4 report "failed fill allocated a line" severity failure;
    -- Invalidate during an outstanding fill: drain it but forbid allocation.
    flush;
    wait until falling_edge(clk);qv<='1';qw<='0';qa<=x"08000010";
    wait until mv='1';wait until falling_edge(clk);inv<='1';
    wait until rising_edge(clk);wait until falling_edge(clk);inv<='0';
    loop wait until rising_edge(clk);exit when qr='1';end loop;qv<='0';
    start_count:=transactions;access_word(x"08000010",'0',x"00000000","0000",x"a5a55a5a");
    assert transactions=start_count+4 report "invalidated fill reallocated stale line" severity failure;
    -- A failing write must invalidate the cached copy, never acknowledge success.
    inject_error<='1';access_word(x"08000010",'1',x"ffffffff","1111",x"00000000",'1');inject_error<='0';
    start_count:=transactions;access_word(x"08000010",'0',x"00000000","0000",x"a5a55a5a");
    assert transactions=start_count+4 report "errored write left a valid cache line" severity failure;
    -- Hinted read hits complete in the presenting cycle; unhinted hits take the
    -- registered READ/LOOKUP path. Both return the same data and touch no memory.
    flush;access_word(x"08000030",'0',x"00000000","0000",x"a5a55a5a",hinted=>true);
    start_count:=transactions;
    access_word(x"08000034",'0',x"00000000","0000",x"a5a55a5a",hinted=>true);
    assert latency=1 report "hinted read hit was not single-cycle: "&integer'image(latency) severity failure;
    access_word(x"08000038",'0',x"00000000","0000",x"a5a55a5a",hinted=>false);
    assert latency=3 report "unhinted read hit latency changed: "&integer'image(latency) severity failure;
    access_word(x"08000034",'1',x"00c0ffee","0110",x"00000000",hinted=>true);
    access_word(x"08000034",'0',x"00000000","0000",x"a5c0ff5a",hinted=>true);
    assert latency=1 report "hinted read after write hit was not single-cycle" severity failure;
    assert transactions=start_count+1 report "hinted hits reached memory" severity failure;
    -- A hinted miss must still fill normally and never return the hinted word early.
    start_count:=transactions;access_word(x"08000070",'0',x"00000000","0000",x"a5a55a5a",hinted=>true);
    assert transactions=start_count+4 report "hinted miss did not fill" severity failure;
    flush;
    for n in 0 to 31 loop golden(n):=memory(n);end loop;
    for n in 0 to 255 loop
      random:=random(30 downto 0)&(random(31) xor random(21) xor random(1) xor random(0));
      nword:=to_integer(random(6 downto 2));wa:=add(x"08000000",std_logic_vector(to_unsigned(nword*4,32)));
      wv:=std_logic_vector(random xor x"ab985743");mask:=std_logic_vector(random(3 downto 0));
      if n mod 11=0 then flush;end if;
      if random(8)='1' then
        access_word(wa,'1',wv,mask,x"00000000",hinted=>random(9)='1');
        for k in 0 to 3 loop if mask(k)='1' then golden(nword)(8*k+7 downto 8*k):=wv(8*k+7 downto 8*k);end if;end loop;
      end if;
      access_word(wa,'0',x"00000000","0000",golden(nword),hinted=>random(10)='1');
    end loop;
    report "CACHE_PASS checks="&integer'image(checks)&" transactions="&integer'image(transactions);finish;
  end process;
  process begin wait for 50 us;assert false report "cache test timeout" severity failure;end process;
end architecture;
