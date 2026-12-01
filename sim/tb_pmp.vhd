library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use ieee.math_real.all;
use work.rv32_pkg.all;
entity tb_pmp is end;
architecture test of tb_pmp is
  signal address:std_logic_vector(33 downto 0):=(others=>'0');
  signal size:std_logic_vector(2 downto 0):="010";
  signal kind,priv:std_logic_vector(1 downto 0):="00";signal allowed:std_logic;
  signal cfg:pmp_cfg_array_t(0 to 3):=(others=>x"00");
  signal pa:pmp_addr_array_t(0 to 3):=(others=>x"00000000");
  signal masks:pmp_addr_array_t(0 to 3);signal word_allowed:std_logic;
begin
  dut:entity work.rv32_pmp generic map(ENTRIES=>4) port map(address,size,kind,priv,cfg,pa,allowed);
  -- Word-granular checker used by the MMU, cross-checked against dut below.
  shared_masks:entity work.rv32_pmp_masks generic map(ENTRIES=>4) port map(cfg,pa,masks);
  word_dut:entity work.rv32_pmp_word generic map(ENTRIES=>4) port map(address,kind,priv,cfg,pa,masks,word_allowed);
  process
    variable checks,agree_allowed:natural:=0;
    variable seed1:positive:=17;variable seed2:positive:=23;variable r:real;
    variable rs:natural;variable ra:std_logic_vector(33 downto 0);
    procedure test(a:std_logic_vector(33 downto 0);s:natural;k,p:std_logic_vector(1 downto 0);expect:std_logic) is
    begin
      address<=a;size<=std_logic_vector(to_unsigned(s,3));kind<=k;priv<=p;wait for 1 ns;
      assert allowed=expect report "PMP permission mismatch addr="&to_hstring(a)&" kind="&to_hstring(k)&" privilege="&to_hstring(p) severity failure;
      checks:=checks+1;
    end;
    procedure low(a,s:natural;k,p:std_logic_vector(1 downto 0);expect:std_logic) is
    begin test(std_logic_vector(to_unsigned(a,34)),s,k,p,expect);end;
  begin
    low(16#1000#,2,"00","11",'1');low(16#1000#,2,"01","01",'0');low(0,0,"10","00",'0');
    pa(0)<=x"00000400";cfg(0)<=x"11"; -- NA4 read only
    low(16#1000#,2,"01","01",'1');low(16#1000#,2,"10","01",'0');low(16#1000#,2,"00","00",'0');
    low(16#1000#,2,"11","11",'1'); -- M bypasses unlocked permissions
    low(16#1004#,2,"01","01",'0');low(16#0ffc#,3,"01","01",'0');
    cfg(0)<=x"91";low(16#1000#,2,"10","11",'0');low(16#1000#,2,"01","11",'1');
    -- Overlap: lowest entry has priority even when a later region permits X.
    cfg(0)<=x"11";pa(1)<=x"00000401";cfg(1)<=x"1f"; -- 16-byte NAPOT
    low(16#1000#,2,"00","01",'0');low(16#1004#,2,"00","01",'1');
    low(16#100c#,2,"11","00",'1');low(16#1010#,0,"01","00",'0');
    low(16#100e#,2,"01","01",'0'); -- partial highest matching region
    low(16#0ffc#,3,"01","11",'0'); -- partial match, even M cannot span entries
    -- TOR uses the preceding address even when the preceding entry is OFF.
    cfg(0)<=x"00";pa(1)<=x"00000800";cfg(1)<=x"0d";
    low(16#0ffc#,2,"00","01",'0');low(16#1000#,2,"00","01",'1');
    low(16#1ffc#,2,"01","01",'1');low(16#1fff#,1,"01","01",'0');low(16#2000#,0,"01","01",'0');
    low(16#1000#,2,"10","01",'0');low(16#1000#,2,"10","11",'1');
    -- Empty/inverted TOR matches nothing.
    pa(1)<=x"00000300";low(16#1000#,2,"01","01",'0');
    -- NAPOT 64-byte range: enumerate every byte and access kind.
    cfg<=(others=>x"00");cfg(0)<=x"1d";pa(0)<=x"00000407"; -- RX
    for offset in 0 to 79 loop
      for access_index in 0 to 3 loop
        if offset<64 and access_index<2 then
          low(16#1000#+offset,0,std_logic_vector(to_unsigned(access_index,2)),"01",'1');
        else low(16#1000#+offset,0,std_logic_vector(to_unsigned(access_index,2)),"01",'0');end if;
      end loop;
    end loop;
    -- Full 34-bit NAPOT space and an access overflowing the physical width.
    cfg(0)<=x"1f";pa(0)<=x"ffffffff";
    test("11"&x"fffffffc",2,"01","00",'1');test("11"&x"ffffffff",1,"01","11",'0');
    -- Highest 4-byte NA4 range, with lock enforcement in M.
    cfg(0)<=x"91";test("11"&x"fffffffc",2,"01","11",'1');test("11"&x"fffffffc",2,"00","11",'0');
    -- Random equivalence of rv32_pmp_word with rv32_pmp for every naturally
    -- aligned access of 1, 2 or 4 bytes, including high and wrapped addresses.
    for trial in 0 to 39999 loop
      for k in 0 to 3 loop
        uniform(seed1,seed2,r);cfg(k)<=std_logic_vector(to_unsigned(integer(floor(r*256.0)),8)) and x"9f";
        uniform(seed1,seed2,r);
        if r<0.25 then pa(k)<=x"ffffffff";
        elsif r<0.5 then uniform(seed1,seed2,r);pa(k)<=std_logic_vector(to_unsigned(integer(floor(r*64.0)),32)) or x"fffffff0";
        else uniform(seed1,seed2,r);pa(k)<=std_logic_vector(to_unsigned(integer(floor(r*64.0)),32));end if;
      end loop;
      uniform(seed1,seed2,r);rs:=integer(floor(r*3.0));
      uniform(seed1,seed2,r);ra:=std_logic_vector(to_unsigned(integer(floor(r*512.0)),34));
      uniform(seed1,seed2,r);if r<0.3 then ra(33 downto 9):=(others=>'1');end if;
      if rs>0 then ra(rs-1 downto 0):=(others=>'0');end if;
      uniform(seed1,seed2,r);kind<=std_logic_vector(to_unsigned(integer(floor(r*4.0)),2));
      uniform(seed1,seed2,r);priv<=std_logic_vector(to_unsigned(integer(floor(r*4.0)),2));
      address<=ra;size<=std_logic_vector(to_unsigned(rs,3));wait for 1 ns;
      assert word_allowed=allowed report "word PMP mismatch addr="&to_hstring(ra)&" size="&integer'image(rs) severity failure;
      if allowed='1' then agree_allowed:=agree_allowed+1;end if;
      checks:=checks+1;
    end loop;
    assert agree_allowed>4000 and agree_allowed<36000 report "random PMP mix is degenerate" severity failure;
    report "PMP_PASS checks="&integer'image(checks);finish;
  end process;
end architecture;
