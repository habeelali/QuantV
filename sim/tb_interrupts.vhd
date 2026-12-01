library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_interrupts is end;
architecture test of tb_interrupts is
  signal clk:std_logic:='0';signal resetn:std_logic:='0';signal device:natural range 0 to 1:=0;
  signal aw,wd,ar,rd:word_t:=(others=>'0');signal ws:std_logic_vector(3 downto 0):="1111";
  signal av,wv,br,arv,rr:std_logic:='0';
  signal awr,wr,bv,arr,rv:std_logic_vector(0 to 1);
  type words_t is array(0 to 1) of word_t;type resp_t is array(0 to 1) of std_logic_vector(1 downto 0);
  signal data:words_t;signal bp,rp:resp_t;
  signal msip,mtip,meip,seip:std_logic;signal time_value:std_logic_vector(63 downto 0);
  signal sources:std_logic_vector(7 downto 0):=(others=>'0');
  signal cav,cwv,carv,pav,pwv,parv:std_logic;
begin
  clk<=not clk after 5 ns;
  cav<=av when device=0 else '0';cwv<=wv when device=0 else '0';carv<=arv when device=0 else '0';
  pav<=av when device=1 else '0';pwv<=wv when device=1 else '0';parv<=arv when device=1 else '0';
  clint:entity work.rv32_clint_axi generic map(CLK_HZ=>100,TIME_HZ=>10)
    port map(clk,resetn,aw,"000",cav,awr(0),wd,ws,cwv,wr(0),bp(0),bv(0),br,
      ar,"000",carv,arr(0),data(0),rp(0),rv(0),rr,msip,mtip,time_value);
  plic:entity work.rv32_plic_axi
    port map(clk,resetn,aw,"000",pav,awr(1),wd,ws,pwv,wr(1),bp(1),bv(1),br,
      ar,"000",parv,arr(1),data(1),rp(1),rv(1),rr,sources,meip,seip);
  process
    variable checks:natural:=0;variable before,after_time:unsigned(63 downto 0);
    procedure ticks(n:positive:=1) is begin for k in 1 to n loop wait until rising_edge(clk);wait until falling_edge(clk);end loop;end;
    procedure send_aw(address:word_t) is begin
      aw<=address;av<='1';loop wait until rising_edge(clk);exit when awr(device)='1';end loop;
      wait until falling_edge(clk);av<='0';
    end;
    procedure send_w(value:word_t;strobe:std_logic_vector(3 downto 0)) is begin
      wd<=value;ws<=strobe;wv<='1';loop wait until rising_edge(clk);exit when wr(device)='1';end loop;
      wait until falling_edge(clk);wv<='0';
    end;
    procedure write_reg(address:word_t;value:word_t;strobe:std_logic_vector(3 downto 0):="1111";
      reverse_order:boolean:=false;response:std_logic_vector(1 downto 0):="00") is
    begin
      if reverse_order then send_w(value,strobe);ticks(3);send_aw(address);
      else send_aw(address);ticks(2);send_w(value,strobe);end if;
      if bv(device)/='1' then wait until bv(device)='1';end if;
      ticks(3);assert bv(device)='1' and bp(device)=response report "write response/backpressure" severity failure;
      br<='1';ticks; br<='0';checks:=checks+1;
    end;
    procedure read_reg(address:word_t;expected:word_t;response:std_logic_vector(1 downto 0):="00";stall:positive:=4) is
      variable held:word_t;
    begin
      ar<=address;arv<='1';loop wait until rising_edge(clk);exit when arr(device)='1';end loop;
      wait until falling_edge(clk);arv<='0';
      if rv(device)/='1' then wait until rv(device)='1';end if;
      held:=data(device);wait for 1 ns;held:=data(device);
      assert held=expected and rp(device)=response report "read mismatch address="&to_hstring(address)&" got="&to_hstring(held)&" expected="&to_hstring(expected) severity failure;
      for k in 1 to stall loop ticks;assert rv(device)='1' and data(device)=held and rp(device)=response report "read response unstable" severity failure;end loop;
      rr<='1';ticks;rr<='0';checks:=checks+1;
    end;
  begin
    ticks(3);resetn<='1';ticks;
    assert msip='0' and mtip='0' and meip='0' and seip='0' severity failure;
    before:=unsigned(time_value);ticks(100);after_time:=unsigned(time_value);
    assert after_time-before=10 report "CLINT divider incorrect" severity failure;checks:=checks+1;
    read_reg(x"02004000",x"ffffffff");read_reg(x"02004004",x"ffffffff");
    write_reg(x"02000000",x"ffffffff","0010");read_reg(x"02000000",x"00000000");
    write_reg(x"02000000",x"ffffffff","0001",true);assert msip='1' severity failure;
    read_reg(x"02000000",x"00000001");write_reg(x"02000000",x"00000000");assert msip='0' severity failure;
    write_reg(x"02004000",x"12345678");write_reg(x"02004000",x"aabbccdd","0101",true);
    read_reg(x"02004000",x"12bb56dd");
    write_reg(x"02004004",x"00000000");write_reg(x"02004000",x"00000000");assert mtip='1' severity failure;
    write_reg(x"02004000",x"ffffffff");assert mtip='0' severity failure;
    write_reg(x"0200bffc",x"00000005");write_reg(x"0200bff8",x"fffffff0");ticks(200);
    assert unsigned(time_value(63 downto 32))=6 report "mtime rollover" severity failure;
    read_reg(x"0200bffc",x"00000006");
    write_reg(x"02000001",x"00000001","1111",false,"10");assert msip='0' severity failure;
    read_reg(x"02000001",x"00000000","10");
    -- Multiple skewed AW/W writes with deterministic byte masks.
    for k in 0 to 63 loop
      write_reg(x"02000000",std_logic_vector(to_unsigned(k mod 2,32)),"0001",k mod 2=0);
      assert msip=flag(k mod 2=1) severity failure;
    end loop;
    device<=1;ticks;
    read_reg(x"40000000",x"00000000");write_reg(x"40000000",x"ffffffff");read_reg(x"40000000",x"00000000");
    write_reg(x"40000004",x"ffffffff");read_reg(x"40000004",x"00000007");
    write_reg(x"40000008",x"00000007", "1111",true);
    write_reg(x"40002000",x"ffffffff");read_reg(x"40002000",x"000001fe");
    write_reg(x"40002080",x"00000002");
    sources<="00000011";ticks(5);sources<=(others=>'0');ticks(5);
    read_reg(x"40001000",x"00000006");assert meip='1' and seip='1' severity failure;
    write_reg(x"40200000",x"00000007");assert meip='0' severity failure;
    read_reg(x"40200004",x"00000001",stall=>12); -- threshold does not gate claim
    assert seip='0' severity failure;
    read_reg(x"40200004",x"00000002");read_reg(x"40200004",x"00000000");
    write_reg(x"40200004",x"00000001");write_reg(x"40200004",x"00000002");
    write_reg(x"40200000",x"00000000");
    sources(0)<='1';ticks(5);read_reg(x"40201004",x"00000001",stall=>12);
    assert meip='0' and seip='0' report "source re-pended before completion" severity failure;
    read_reg(x"40001000",x"00000000");
    write_reg(x"40201004",x"00000001","0001");assert seip='0' report "partial completion accepted" severity failure;
    write_reg(x"40201004",x"00000009");assert seip='0' severity failure;
    write_reg(x"40201004",x"00000001");ticks(4);assert meip='1' and seip='1' severity failure;
    read_reg(x"40200004",x"00000001");
    sources(0)<='0';ticks(4);
    write_reg(x"40002000",x"00000000");
    write_reg(x"40200004",x"00000001"); -- disabled-context completion ignored
    sources(0)<='1';ticks(5);read_reg(x"40001000",x"00000000");
    write_reg(x"40201004",x"00000001");ticks(4);read_reg(x"40001000",x"00000002");
    sources<=(others=>'0');ticks(4);read_reg(x"40201004",x"00000001");write_reg(x"40201004",x"00000001");
    write_reg(x"40000020",x"00000003");write_reg(x"40002000",x"00000100","0010");
    sources(7)<='1';ticks(5);sources(7)<='0';ticks(4);
    assert meip='1' and seip='0' severity failure;
    read_reg(x"40200004",x"00000008");write_reg(x"40200004",x"00000008");
    read_reg(x"40001000",x"00000000");
    resetn<='0';ticks(3);resetn<='1';ticks;
    assert meip='0' and seip='0' and msip='0' and mtip='0' severity failure;
    -- A priority-zero source stays pending but cannot notify or be claimed.
    write_reg(x"40002000",x"00000008");sources(2)<='1';ticks(5);sources(2)<='0';ticks(4);
    assert meip='0' severity failure;read_reg(x"40200004",x"00000000");
    read_reg(x"40001000",x"00000008");write_reg(x"4000000c",x"00000001");
    assert meip='1' severity failure;read_reg(x"40200004",x"00000003");write_reg(x"40200004",x"00000003");
    device<=0;ticks;
    -- Reset aborts an unmatched AW; a later W cannot resurrect that write.
    send_aw(x"02000000");resetn<='0';ticks(3);resetn<='1';ticks;
    send_w(x"00000001","1111");ticks(4);
    assert bv(0)='0' and msip='0' report "reset retained unmatched AW" severity failure;
    send_aw(x"02000000");ticks(3);assert bv(0)='1' and msip='1' severity failure;
    br<='1';ticks;br<='0';checks:=checks+1;
    -- Reset also aborts W. Both directions remain usable afterward.
    send_w(x"00000000","1111");resetn<='0';ticks(3);resetn<='1';ticks;
    send_aw(x"02000000");ticks(4);assert bv(0)='0' and msip='0' severity failure;
    send_w(x"00000001","1111");ticks(3);assert bv(0)='1' and msip='1' severity failure;
    br<='1';ticks;br<='0';checks:=checks+1;
    -- Simultaneous read/write channels progress with independently stalled R/B.
    aw<=x"02000000";wd<=x"00000000";ws<="1111";ar<=x"02004000";
    av<='1';wv<='1';arv<='1';wait until rising_edge(clk);
    assert awr(0)='1' and wr(0)='1' and arr(0)='1' severity failure;
    wait until falling_edge(clk);av<='0';wv<='0';arv<='0';ticks(4);
    assert bv(0)='1' and rv(0)='1' and data(0)=x"ffffffff" and msip='0' severity failure;
    rr<='1';ticks;rr<='0';ticks(3);
    assert bv(0)='1' and rv(0)='0' severity failure;br<='1';ticks;br<='0';checks:=checks+1;
    report "INTERRUPTS_PASS checks="&integer'image(checks);finish;
  end process;
  process begin wait for 1 ms;assert false report "interrupt unit timed out" severity failure;end process;
end architecture;
