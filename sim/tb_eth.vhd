-- Unit test of rv32_eth_mac through its native register/buffer port and MII.
-- The bench's CRC-32 is checked against the standard "123456789" vector, then
-- used to build received frames and to check transmitted FCS fields.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_eth is end;
architecture test of tb_eth is
  type bytes_t is array(natural range <>) of std_logic_vector(7 downto 0);
  signal clk,rx_clk,tx_clk:std_logic:='0';
  signal resetn:std_logic:='0';
  signal req_valid,req_write,req_ready,irq:std_logic:='0';
  signal req_addr,req_wdata,req_rdata:word_t:=(others=>'0');
  signal req_wstrb:std_logic_vector(3 downto 0):="0000";
  signal rx_dv,tx_en:std_logic:='0';
  signal rxd,txd:std_logic_vector(3 downto 0):=x"0";
  signal mii_period:time:=40 ns;
  -- Transmit monitor: last captured frame (preamble through FCS).
  signal tx_frame:bytes_t(0 to 1599);signal tx_count,tx_frames:natural:=0;
  signal tx_gap_ok:boolean:=true;
  function crc32(data:bytes_t) return std_logic_vector is
    variable c:std_logic_vector(31 downto 0):=(others=>'1');
  begin
    for n in data'range loop
      for b in 0 to 7 loop
        if (c(0) xor data(n)(b))='1' then c:=('0'&c(31 downto 1)) xor x"edb88320";
        else c:='0'&c(31 downto 1);end if;
      end loop;
    end loop;
    return not c;
  end;
  function pattern(n,seed:natural) return std_logic_vector is
  begin return std_logic_vector(to_unsigned((n*37+seed*11+5) mod 256,8));end;
begin
  clk<=not clk after 10 ns;
  rx_clk<=not rx_clk after mii_period/2;
  tx_clk<=not tx_clk after mii_period/2+3 ns when now<1 ns else not tx_clk after mii_period/2;
  dut:entity work.rv32_eth_mac port map(clk,resetn,req_valid,req_write,req_addr,req_wdata,req_wstrb,req_ready,req_rdata,
    irq,rx_clk,rx_dv,rxd,tx_clk,tx_en,txd);

  -- PHY side of transmit: assemble nibbles (low first) on TX_CLK.
  monitor:process(tx_clk)
    variable nibbles,idle:natural:=0;variable low:std_logic_vector(3 downto 0);
    variable active:boolean:=false;
  begin
    if rising_edge(tx_clk) then
      if tx_en='1' then
        if not active and idle<24 and tx_frames>0 then tx_gap_ok<=false;end if;
        active:=true;idle:=0;
        if nibbles mod 2=0 then low:=txd;else tx_frame(nibbles/2)<=txd&low;end if;
        nibbles:=nibbles+1;
      else
        if active then tx_count<=nibbles/2;tx_frames<=tx_frames+1;nibbles:=0;end if;
        active:=false;idle:=idle+1;
      end if;
    end if;
  end process;

  stimulus:process
    variable v:word_t;variable checks:natural:=0;
    procedure bus_access(write:std_logic;a:natural;d:word_t;s:std_logic_vector(3 downto 0)) is
    begin
      wait until rising_edge(clk);
      req_valid<='1';req_write<=write;req_addr<=std_logic_vector(to_unsigned(16#10020000#+a,32));
      req_wdata<=d;req_wstrb<=s;
      loop wait until rising_edge(clk);exit when req_ready='1';end loop;
      v:=req_rdata;req_valid<='0';
    end;
    procedure wr(a:natural;d:natural) is
    begin bus_access('1',a,std_logic_vector(to_unsigned(d,32)),"1111");end;
    procedure rd(a:natural) is
    begin bus_access('0',a,x"00000000","0000");end;
    procedure expect(a:natural;e:natural;what:string) is
    begin
      rd(a);assert unsigned(v)=e report what&": read "&to_hstring(v)&" expected "&integer'image(e) severity failure;
      checks:=checks+1;
    end;
    procedure wait_mii(n:natural) is
    begin for k in 1 to n loop wait until rising_edge(rx_clk);end loop;end;
    -- Drive one frame: preamble, SFD, data, FCS (optionally corrupted).
    procedure send(data:bytes_t;bad_crc:boolean) is
      variable fcs:std_logic_vector(31 downto 0);variable b:std_logic_vector(7 downto 0);
    begin
      fcs:=crc32(data);if bad_crc then fcs(5):=not fcs(5);end if;
      wait until falling_edge(rx_clk);
      rx_dv<='1';
      for k in 1 to 15 loop rxd<=x"5";wait until falling_edge(rx_clk);end loop;
      rxd<=x"d";wait until falling_edge(rx_clk);
      for n in 0 to data'length+3 loop
        if n<data'length then b:=data(data'low+n);else b:=fcs(8*(n-data'length)+7 downto 8*(n-data'length));end if;
        rxd<=b(3 downto 0);wait until falling_edge(rx_clk);
        rxd<=b(7 downto 4);wait until falling_edge(rx_clk);
      end loop;
      rx_dv<='0';rxd<=x"0";
      wait_mii(24);
    end;
    procedure frame_of(len,seed:natural;variable f:out bytes_t) is
    begin for n in 0 to len-1 loop f(n):=pattern(n,seed);end loop;end;
    -- Check a delivered receive slot against its pattern, then release it.
    procedure receive(len,seed,slot:natural) is
      variable e:std_logic_vector(7 downto 0);
    begin
      expect(16#10#,1,"writer pending");expect(16#00#,slot,"writer slot");expect(16#04#,len,"writer length");
      for n in 0 to (len-1)/4 loop
        rd(16#8000#+slot*2048+n*4);
        for lane in 0 to 3 loop
          if 4*n+lane<len then
            e:=pattern(4*n+lane,seed);
            assert v(8*lane+7 downto 8*lane)=e report "receive data byte "&integer'image(4*n+lane) severity failure;
          end if;
        end loop;
      end loop;
      checks:=checks+1;
      wr(16#10#,1);
    end;
    -- Queue a transmit from slot and check the captured frame on the wire.
    procedure transmit(len,seed,slot:natural) is
      variable w:word_t;variable sent:natural;variable payload:bytes_t(0 to 1599);
      variable wire:natural;variable fcs:std_logic_vector(31 downto 0);
    begin
      for n in 0 to (len-1)/4 loop
        for lane in 0 to 3 loop w(8*lane+7 downto 8*lane):=pattern(4*n+lane,seed);end loop;
        bus_access('1',16#a000#+slot*2048+n*4,w,"1111");
      end loop;
      sent:=tx_frames;
      wr(16#24#,slot);wr(16#28#,len);wr(16#18#,1);
      wait until tx_frames=sent+1 for 200 us;
      assert tx_frames=sent+1 report "frame not transmitted" severity failure;
      wire:=len;if wire<60 then wire:=60;end if;
      assert tx_count=8+wire+4 report "transmitted length "&integer'image(tx_count) severity failure;
      for n in 0 to 6 loop assert tx_frame(n)=x"55" report "preamble" severity failure;end loop;
      assert tx_frame(7)=x"d5" report "SFD" severity failure;
      for n in 0 to wire-1 loop
        if n<len then payload(n):=pattern(n,seed);else payload(n):=x"00";end if;
        assert tx_frame(8+n)=payload(n) report "transmit byte "&integer'image(n) severity failure;
      end loop;
      fcs:=crc32(payload(0 to wire-1));
      for n in 0 to 3 loop
        assert tx_frame(8+wire+n)=fcs(8*n+7 downto 8*n) report "transmit FCS byte "&integer'image(n) severity failure;
      end loop;
      checks:=checks+1;
    end;
    variable f:bytes_t(0 to 1599);
    variable check:bytes_t(0 to 8);
  begin
    for n in 0 to 8 loop check(n):=std_logic_vector(to_unsigned(16#31#+n,8));end loop; -- "123456789"
    assert crc32(check)=x"cbf43926" report "bench CRC-32 reference" severity failure;
    wait for 200 ns;resetn<='1';wait for 200 ns;
    expect(16#1c#,1,"reader ready after reset");expect(16#20#,0,"reader level");
    expect(16#10#,0,"no receive pending");expect(16#38#,1,"preamble/CRC in hardware");
    -- Transmit: minimum, padded, odd and maximum-length frames from both slots.
    transmit(60,1,0);transmit(14,2,1);transmit(61,3,0);transmit(1514,4,1);transmit(1,5,0);
    assert tx_gap_ok report "interframe gap shorter than 96 bit times" severity failure;
    expect(16#30#,1,"reader done event");
    wr(16#34#,1);wait for 100 ns;assert irq='1' report "reader interrupt" severity failure;
    wr(16#30#,1);expect(16#30#,0,"reader event cleared");wait for 100 ns;
    assert irq='0' report "reader interrupt cleared" severity failure;
    -- Two queued transmits fill the queue; READY drops, LEVEL counts.
    for n in 0 to 255 loop bus_access('1',16#a000#+n*4,x"ffffffff","1111");end loop;
    wr(16#24#,0);wr(16#28#,1000);wr(16#18#,1);wr(16#24#,1);wr(16#28#,1000);wr(16#18#,1);
    expect(16#1c#,0,"reader full");expect(16#20#,2,"reader level 2");
    wait until tx_frames>=7 for 500 us;wait for 2 us;
    expect(16#1c#,1,"reader drained");expect(16#20#,0,"reader level drained");
    wr(16#30#,1);wr(16#34#,0);
    -- Receive: frames land in slots 0,1,... and are released in order.
    wr(16#14#,1);
    frame_of(64,7,f);send(f(0 to 63),false);
    wait for 200 ns;assert irq='1' report "writer interrupt" severity failure;
    receive(64,7,0);
    frame_of(1514,8,f);send(f(0 to 1513),false);receive(1514,8,1);
    frame_of(60,9,f);send(f(0 to 59),false);receive(60,9,2);
    wait for 200 ns;assert irq='0' report "writer interrupt cleared" severity failure;
    -- Bad CRC and runts are dropped and counted.
    frame_of(100,10,f);send(f(0 to 99),true);
    expect(16#10#,0,"bad CRC not delivered");expect(16#40#,1,"CRC error count");
    frame_of(40,11,f);send(f(0 to 39),false);
    expect(16#10#,0,"runt not delivered");expect(16#08#,1,"runt counted");
    -- Five frames into four slots: the fifth is dropped and counted.
    for k in 0 to 4 loop frame_of(80+k,20+k,f);send(f(0 to 79+k),false);end loop;
    expect(16#08#,2,"overflow counted");
    for k in 0 to 3 loop receive(80+k,20+k,(3+k) mod 4);end loop;
    expect(16#10#,0,"all slots released");
    -- 10 Mbit/s: 2.5 MHz MII clocks.
    mii_period<=400 ns;wait for 2 us;
    frame_of(98,30,f);send(f(0 to 97),false);receive(98,30,3);
    transmit(98,31,1);
    report "ETH_PASS checks="&integer'image(checks);finish;
  end process;
end architecture;
