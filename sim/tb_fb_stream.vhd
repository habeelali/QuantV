-- Unit test of rv32_fb_stream with rv32_eth_mac: a subscription frame on MII
-- receive starts the stream; an AXI read model (with stalls) serves DDR bytes
-- equal to their address; every transmitted frame is checked for length,
-- FCS, Ethernet/IPv4/UDP headers (including the IPv4 checksum), the line
-- header and the pixel bytes. A CPU frame queued mid-stream must also go out
-- (the transmitter alternates sources). Without keepalives the stream stops.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_fb_stream is end;
architecture test of tb_fb_stream is
  type bytes_t is array(natural range <>) of std_logic_vector(7 downto 0);
  constant BASE:natural:=16#0F000000#;
  constant W:natural:=64;constant H:natural:=3;constant STRIDE:natural:=256;constant LB:natural:=128;
  constant FLEN:natural:=LB+52;
  signal clk,rx_clk,tx_clk:std_logic:='0';
  signal resetn:std_logic:='0';
  signal req_valid,req_write,req_ready,irq:std_logic:='0';
  signal req_addr,req_wdata,req_rdata:word_t:=(others=>'0');
  signal req_wstrb:std_logic_vector(3 downto 0):="0000";
  signal rx_dv,tx_en:std_logic:='0';
  signal rxd,txd:std_logic_vector(3 downto 0):=x"0";
  signal araddr:std_logic_vector(31 downto 0);signal arlen:std_logic_vector(7 downto 0);
  signal arsize:std_logic_vector(2 downto 0);signal arburst:std_logic_vector(1 downto 0);
  signal arcache:std_logic_vector(3 downto 0);signal arprot:std_logic_vector(2 downto 0);
  signal arvalid,arready,rlast,rvalid,rready:std_logic:='0';
  signal rdata:std_logic_vector(63 downto 0):=(others=>'0');
  signal sw_en,sq_push,sq_full,sub_t:std_logic;signal sw_addr:std_logic_vector(9 downto 0);
  signal sw_data,sub_board_ip,sub_pc_ip:std_logic_vector(31 downto 0);signal sq_length:std_logic_vector(10 downto 0);
  signal sub_board_mac,sub_pc_mac:std_logic_vector(47 downto 0);signal sub_pc_port,sub_period:std_logic_vector(15 downto 0);
  signal tx_frame:bytes_t(0 to 1599);signal tx_count,tx_frames:natural:=0;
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
  function b8(v:natural) return std_logic_vector is begin return std_logic_vector(to_unsigned(v mod 256,8));end;
  function u16(a,b:std_logic_vector(7 downto 0)) return natural is
    variable t:std_logic_vector(15 downto 0);
  begin t:=a&b;return to_integer(unsigned(t));end;
begin
  clk<=not clk after 10 ns;
  rx_clk<=not rx_clk after 20 ns;
  tx_clk<=not tx_clk after 20 ns;
  mac:entity work.rv32_eth_mac port map(clk=>clk,resetn=>resetn,req_valid=>req_valid,req_write=>req_write,
    req_addr=>req_addr,req_wdata=>req_wdata,req_wstrb=>req_wstrb,req_ready=>req_ready,req_rdata=>req_rdata,irq=>irq,
    mii_rx_clk=>rx_clk,mii_rx_dv=>rx_dv,mii_rxd=>rxd,mii_tx_clk=>tx_clk,mii_tx_en=>tx_en,mii_txd=>txd,
    sw_en=>sw_en,sw_addr=>sw_addr,sw_data=>sw_data,sq_push=>sq_push,sq_length=>sq_length,sq_full=>sq_full,
    sub_t=>sub_t,sub_board_mac=>sub_board_mac,sub_pc_mac=>sub_pc_mac,sub_board_ip=>sub_board_ip,
    sub_pc_ip=>sub_pc_ip,sub_pc_port=>sub_pc_port,sub_period=>sub_period);
  stream:entity work.rv32_fb_stream
    generic map(FB_BASE=>x"0F000000",WIDTH=>W,HEIGHT=>H,STRIDE=>STRIDE,LINE_BYTES=>LB,
      CLK_HZ=>100000,DEFAULT_PERIOD_MS=>1,KEEPALIVE_CYCLES=>20000)
    port map(clk=>clk,resetn=>resetn,m_axi_araddr=>araddr,m_axi_arlen=>arlen,m_axi_arsize=>arsize,
      m_axi_arburst=>arburst,m_axi_arcache=>arcache,m_axi_arprot=>arprot,m_axi_arvalid=>arvalid,
      m_axi_arready=>arready,m_axi_rdata=>rdata,m_axi_rresp=>"00",m_axi_rlast=>rlast,m_axi_rvalid=>rvalid,
      m_axi_rready=>rready,
      sw_en=>sw_en,sw_addr=>sw_addr,sw_data=>sw_data,sq_push=>sq_push,sq_length=>sq_length,sq_full=>sq_full,
      sub_t=>sub_t,sub_board_mac=>sub_board_mac,sub_pc_mac=>sub_pc_mac,sub_board_ip=>sub_board_ip,
      sub_pc_ip=>sub_pc_ip,sub_pc_port=>sub_pc_port,sub_period=>sub_period);

  -- AXI read slave: byte at address A reads as A mod 256; random-ish stalls.
  axi:process
    variable a,beats:natural;variable n:natural:=0;
  begin
    arready<='0';rvalid<='0';rlast<='0';
    loop
      wait until rising_edge(clk);
      if arvalid='1' then
        n:=n+1;
        for k in 1 to n mod 4 loop wait until rising_edge(clk);end loop;
        arready<='1';
        a:=to_integer(unsigned(araddr))-BASE;beats:=to_integer(unsigned(arlen))+1;
        assert arsize="011" and arburst="01" report "burst type" severity failure;
        assert a mod 128=0 report "burst alignment" severity failure;
        wait until rising_edge(clk);arready<='0';
        for k in 1 to 5 loop wait until rising_edge(clk);end loop;
        for beat in 0 to beats-1 loop
          if (beat+n) mod 5=0 then rvalid<='0';wait until rising_edge(clk);end if;
          for i in 0 to 7 loop rdata(8*i+7 downto 8*i)<=b8(BASE+a+8*beat+i);end loop;
          rvalid<='1';rlast<=flag(beat=beats-1);
          loop wait until rising_edge(clk);exit when rready='1';end loop;
        end loop;
        rvalid<='0';rlast<='0';
      end if;
    end loop;
  end process;

  monitor:process(tx_clk)
    variable nibbles:natural:=0;variable low:std_logic_vector(3 downto 0);variable active:boolean:=false;
  begin
    if rising_edge(tx_clk) then
      if tx_en='1' then
        active:=true;
        if nibbles mod 2=0 then low:=txd;else tx_frame(nibbles/2)<=txd&low;end if;
        nibbles:=nibbles+1;
      elsif active then tx_count<=nibbles/2;tx_frames<=tx_frames+1;nibbles:=0;active:=false;
      end if;
    end if;
  end process;

  stimulus:process
    variable v:word_t;variable sub:bytes_t(0 to 59);variable f:bytes_t(0 to 1599);
    variable seen:natural;variable lines,cpu_frames,frames:natural:=0;variable line,fno:natural;
    variable sum:natural;
    procedure bus_access(write:std_logic;a:natural;d:word_t) is
    begin
      wait until rising_edge(clk);
      req_valid<='1';req_write<=write;req_addr<=std_logic_vector(to_unsigned(16#10020000#+a,32));
      req_wdata<=d;req_wstrb<="1111";
      loop wait until rising_edge(clk);exit when req_ready='1';end loop;
      v:=req_rdata;req_valid<='0';
    end;
    procedure wr(a,d:natural) is begin bus_access('1',a,std_logic_vector(to_unsigned(d,32)));end;
    procedure send(data:bytes_t) is
      variable fcs:std_logic_vector(31 downto 0);variable b:std_logic_vector(7 downto 0);
    begin
      fcs:=crc32(data);
      wait until falling_edge(rx_clk);rx_dv<='1';
      for k in 1 to 15 loop rxd<=x"5";wait until falling_edge(rx_clk);end loop;
      rxd<=x"d";wait until falling_edge(rx_clk);
      for n in 0 to data'length+3 loop
        if n<data'length then b:=data(data'low+n);else b:=fcs(8*(n-data'length)+7 downto 8*(n-data'length));end if;
        rxd<=b(3 downto 0);wait until falling_edge(rx_clk);
        rxd<=b(7 downto 4);wait until falling_edge(rx_clk);
      end loop;
      rx_dv<='0';rxd<=x"0";
    end;
    -- Check the frame just captured: either a stream line or the CPU frame.
    procedure check_frame is
      variable len:natural;
    begin
      len:=tx_count-12;
      for n in 0 to len-1 loop f(n):=tx_frame(8+n);end loop;
      assert tx_frame(7)=x"d5" report "SFD" severity failure;
      assert crc32(f(0 to len-1))=tx_frame(8+len+3)&tx_frame(8+len+2)&tx_frame(8+len+1)&tx_frame(8+len)
        report "FCS" severity failure;
      if f(0)=x"02" and f(6)=x"02" then
        -- CPU frame: payload pattern from bytes 12 on.
        assert len=100 report "CPU frame length" severity failure;
        for n in 12 to 99 loop assert f(n)=b8(n*7) report "CPU frame data" severity failure;end loop;
        cpu_frames:=cpu_frames+1;return;
      end if;
      assert len=FLEN report "stream frame length "&integer'image(len) severity failure;
      for n in 0 to 5 loop
        assert f(n)=b8(16#a0#+n) report "destination MAC" severity failure;
        assert f(6+n)=b8(16#b0#+n) report "source MAC" severity failure;
      end loop;
      assert f(12)=x"08" and f(13)=x"00" and f(14)=x"45" and f(23)=x"11" report "IPv4/UDP" severity failure;
      assert u16(f(16),f(17))=FLEN-14 report "IP length" severity failure;
      assert f(26)=x"0a" and f(29)=x"02" and f(30)=x"0a" and f(33)=x"01" report "IP addresses" severity failure;
      sum:=0;
      for n in 0 to 9 loop sum:=sum+u16(f(14+2*n),f(15+2*n));end loop;
      while sum>16#ffff# loop sum:=(sum mod 65536)+sum/65536;end loop;
      assert sum=16#ffff# report "IPv4 checksum" severity failure;
      assert f(34)=x"13" and f(35)=x"8c" and f(36)=x"c3" and f(37)=x"50" report "UDP ports" severity failure;
      assert u16(f(38),f(39))=FLEN-34 report "UDP length" severity failure;
      fno:=u16(f(42),f(43));line:=u16(f(44),f(45));
      assert line=lines mod H report "line order: got "&integer'image(line) severity failure;
      assert fno=lines/H report "frame number" severity failure;
      assert u16(f(46),f(47))=W and u16(f(48),f(49))=H report "geometry" severity failure;
      assert f(50)=x"05" and f(51)=x"65" report "format" severity failure;
      for j in 0 to LB-1 loop
        assert f(52+j)=b8(BASE+line*STRIDE+j) report "pixel byte "&integer'image(j) severity failure;
      end loop;
      lines:=lines+1;
    end;
  begin
    wait for 100 ns;resetn<='1';
    wr(16#14#,1);wr(16#34#,1); -- writer/reader events enabled (as Linux does)
    -- Subscription: to the board (02:00:00:00:00:02 at 10.10.10.2) from
    -- a0..a5 at 10.10.10.1, UDP 50000 -> 5004, payload "RVFB" + period 1 ms.
    for n in 0 to 59 loop sub(n):=x"00";end loop;
    for n in 0 to 5 loop sub(n):=b8(16#b0#+n);sub(6+n):=b8(16#a0#+n);end loop;
    sub(12):=x"08";sub(14):=x"45";sub(23):=x"11";
    sub(26):=x"0a";sub(27):=x"0a";sub(28):=x"0a";sub(29):=x"01";
    sub(30):=x"0a";sub(31):=x"0a";sub(32):=x"0a";sub(33):=x"02";
    sub(34):=x"c3";sub(35):=x"50";sub(36):=x"13";sub(37):=x"8c";
    sub(42):=x"52";sub(43):=x"56";sub(44):=x"46";sub(45):=x"42";sub(46):=x"00";sub(47):=x"01";
    send(sub);
    -- The subscription still reaches software.
    wait for 1 us;
    bus_access('0',16#0c#,x"00000000");assert v(0)='1' report "subscription not delivered" severity failure;
    -- Collect two frames' worth of lines; queue a CPU frame along the way.
    seen:=tx_frames;
    while lines<2*H loop
      wait until tx_frames>seen for 2 ms;
      assert tx_frames>seen report "stream stalled after "&integer'image(lines)&" lines" severity failure;
      seen:=seen+1;check_frame;
      if lines=2 and cpu_frames=0 then
        for n in 0 to 24 loop
          bus_access('1',16#a000#+n*4,b8(n*28+3*7)&b8(n*28+2*7)&b8(n*28+7)&b8(n*28));
        end loop;
        -- Bytes 0..11: CPU MAC header marker (02 .. / 02 ..).
        bus_access('1',16#a000#,x"00000002");bus_access('1',16#a004#,x"00020000");
        bus_access('1',16#a008#,x"00000000");
        wr(16#24#,0);wr(16#28#,100);wr(16#18#,1);
      end if;
    end loop;
    while cpu_frames=0 loop
      wait until tx_frames>seen for 2 ms;
      assert tx_frames>seen report "CPU frame starved" severity failure;
      seen:=seen+1;check_frame;
    end loop;
    -- No keepalive: the stream must stop within the keepalive window.
    wait for 600 us;seen:=tx_frames;wait for 600 us;
    assert tx_frames=seen report "stream did not stop" severity failure;
    report "FB_STREAM_PASS lines="&integer'image(lines)&" cpu_frames="&integer'image(cpu_frames);
    finish;
  end process;
end architecture;
