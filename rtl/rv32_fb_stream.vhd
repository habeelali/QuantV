-- Framebuffer streamer: reads the Linux framebuffer straight from DDR
-- over an AXI read port and sends it out of the PL Ethernet MAC as UDP, one
-- display line per packet, with no work for the RISC-V core.
--
-- Subscription: a viewer sends UDP to port 5004 with payload "RVFB" plus a
-- big-endian 16-bit frame period in ms (0 = default). The MAC's receive snoop
-- hands over the addresses of that packet; replies go back to the viewer's
-- MAC/IP/port from the board's MAC/IP as the viewer addressed them. Streaming
-- stops KEEPALIVE_CYCLES after the last subscription (viewers resend every 1 s).
--
-- Packet (LINE_BYTES + 52 bytes, no FCS): Ethernet II, IPv4 (no options, DF,
-- TTL 64), UDP from port 5004 (checksum 0), then a 10-byte header of
-- big-endian 16-bit fields: frame number, line number, width, height,
-- format (0x0565 = RGB565 little-endian pixels), then the line's pixels.
-- Lines are read as 16-beat 64-bit INCR bursts, so LINE_BYTES and STRIDE must be
-- multiples of 128 and FB_BASE 128-byte aligned (no burst crosses 4 KB).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_fb_stream is
  generic(FB_BASE:std_logic_vector(31 downto 0):=x"0F000000";
    WIDTH:positive:=640;HEIGHT:positive:=480;STRIDE:positive:=1280;LINE_BYTES:positive:=1280;
    CLK_HZ:positive:=50000000;DEFAULT_PERIOD_MS:positive:=80;KEEPALIVE_CYCLES:positive:=150000000);
  port(clk,resetn:in std_logic;
    -- AXI4 read-only master, 64-bit data.
    m_axi_araddr:out std_logic_vector(31 downto 0);m_axi_arlen:out std_logic_vector(7 downto 0);
    m_axi_arsize:out std_logic_vector(2 downto 0);m_axi_arburst:out std_logic_vector(1 downto 0);
    m_axi_arcache:out std_logic_vector(3 downto 0);m_axi_arprot:out std_logic_vector(2 downto 0);
    m_axi_arvalid:out std_logic;m_axi_arready:in std_logic;
    m_axi_rdata:in std_logic_vector(63 downto 0);m_axi_rresp:in std_logic_vector(1 downto 0);
    m_axi_rlast,m_axi_rvalid:in std_logic;m_axi_rready:out std_logic;
    -- MAC stream slots and subscription snoop.
    sw_en:out std_logic;sw_addr:out std_logic_vector(9 downto 0);sw_data:out word_t;
    sq_push:out std_logic;sq_length:out std_logic_vector(10 downto 0);sq_full:in std_logic;
    sub_t:in std_logic;sub_board_mac,sub_pc_mac:in std_logic_vector(47 downto 0);
    sub_board_ip,sub_pc_ip:in std_logic_vector(31 downto 0);sub_pc_port,sub_period:in std_logic_vector(15 downto 0));
end entity;
architecture rtl of rv32_fb_stream is
  constant HDR_WORDS:natural:=13;
  constant FRAME_BYTES:natural:=LINE_BYTES+52;
  constant BURSTS:natural:=LINE_BYTES/128;
  constant MS_CYCLES:natural:=CLK_HZ/1000;
  type bytes_t is array(0 to 51) of std_logic_vector(7 downto 0);
  type state_t is (S_IDLE,S_WAIT,S_HDR,S_AR,S_R,S_PUSH,S_GAP);
  signal state:state_t:=S_IDLE;
  signal sub_s:std_logic_vector(2 downto 0):="000";
  signal board_mac,pc_mac:std_logic_vector(47 downto 0):=(others=>'0');
  signal board_ip,pc_ip:std_logic_vector(31 downto 0):=(others=>'0');
  signal pc_port:std_logic_vector(15 downto 0):=(others=>'0');
  signal period_ms:unsigned(15 downto 0):=to_unsigned(DEFAULT_PERIOD_MS,16);
  signal keep:natural range 0 to KEEPALIVE_CYCLES:=0;
  signal ms_pre:natural range 0 to MS_CYCLES-1:=0;
  signal ms_count:unsigned(15 downto 0):=(others=>'0');
  signal checksum:std_logic_vector(15 downto 0):=(others=>'0');
  signal frame_no,line_no:unsigned(15 downto 0):=(others=>'0');
  signal line_addr:unsigned(31 downto 0):=(others=>'0');
  signal burst:natural range 0 to BURSTS:=0;
  signal word_idx:unsigned(8 downto 0):=(others=>'0');
  signal slot,phase,last:std_logic:='0';
  signal high:word_t:=(others=>'0');
  signal hdr:bytes_t;
  attribute ASYNC_REG:string;
  attribute ASYNC_REG of sub_s:signal is "TRUE";
  function be16(v:natural) return std_logic_vector is begin return std_logic_vector(to_unsigned(v,16));end;
begin
  m_axi_arlen<=x"0f";m_axi_arsize<="011";m_axi_arburst<="01";m_axi_arcache<="0011";m_axi_arprot<="000";
  m_axi_araddr<=std_logic_vector(line_addr+to_unsigned(burst*128,32));
  m_axi_arvalid<=flag(state=S_AR);
  m_axi_rready<=flag(state=S_R and phase='0');
  sq_length<=std_logic_vector(to_unsigned(FRAME_BYTES,11));

  -- Header bytes (network order) for the current line.
  process(all)
    variable h:bytes_t;variable t:std_logic_vector(15 downto 0);
  begin
    for i in 0 to 5 loop
      h(i):=pc_mac(47-8*i downto 40-8*i);h(6+i):=board_mac(47-8*i downto 40-8*i);
    end loop;
    h(12):=x"08";h(13):=x"00";
    h(14):=x"45";h(15):=x"00";t:=be16(FRAME_BYTES-14);h(16):=t(15 downto 8);h(17):=t(7 downto 0);
    h(18):=x"00";h(19):=x"00";h(20):=x"40";h(21):=x"00";h(22):=x"40";h(23):=x"11";
    h(24):=checksum(15 downto 8);h(25):=checksum(7 downto 0);
    for i in 0 to 3 loop
      h(26+i):=board_ip(31-8*i downto 24-8*i);h(30+i):=pc_ip(31-8*i downto 24-8*i);
    end loop;
    h(34):=x"13";h(35):=x"8c";h(36):=pc_port(15 downto 8);h(37):=pc_port(7 downto 0);
    t:=be16(FRAME_BYTES-34);h(38):=t(15 downto 8);h(39):=t(7 downto 0);h(40):=x"00";h(41):=x"00";
    h(42):=std_logic_vector(frame_no(15 downto 8));h(43):=std_logic_vector(frame_no(7 downto 0));
    h(44):=std_logic_vector(line_no(15 downto 8));h(45):=std_logic_vector(line_no(7 downto 0));
    t:=be16(WIDTH);h(46):=t(15 downto 8);h(47):=t(7 downto 0);
    t:=be16(HEIGHT);h(48):=t(15 downto 8);h(49):=t(7 downto 0);
    h(50):=x"05";h(51):=x"65";
    hdr<=h;
  end process;

  process(clk)
    variable sum:unsigned(19 downto 0);variable w:natural range 0 to 15;
  begin
    if rising_edge(clk) then
      sw_en<='0';sq_push<='0';
      -- IPv4 header checksum over the fixed fields and the addresses.
      sum:=to_unsigned(16#4500#,20)+to_unsigned(FRAME_BYTES-14,20)+to_unsigned(16#4000#,20)+to_unsigned(16#4011#,20)
        +unsigned(board_ip(31 downto 16))+unsigned(board_ip(15 downto 0))
        +unsigned(pc_ip(31 downto 16))+unsigned(pc_ip(15 downto 0));
      sum:=resize(sum(15 downto 0),20)+resize(sum(19 downto 16),20);
      sum:=resize(sum(15 downto 0),20)+resize(sum(19 downto 16),20);
      checksum<=not std_logic_vector(sum(15 downto 0));
      if resetn='0' then
        state<=S_IDLE;sub_s<="000";keep<=0;ms_pre<=0;ms_count<=(others=>'0');
        frame_no<=(others=>'0');line_no<=(others=>'0');slot<='0';phase<='0';burst<=0;
        period_ms<=to_unsigned(DEFAULT_PERIOD_MS,16);
      else
        sub_s<=sub_s(1 downto 0)&sub_t;
        if (sub_s(2) xor sub_s(1))='1' then
          board_mac<=sub_board_mac;pc_mac<=sub_pc_mac;board_ip<=sub_board_ip;pc_ip<=sub_pc_ip;
          pc_port<=sub_pc_port;keep<=KEEPALIVE_CYCLES;
          if unsigned(sub_period)=0 then period_ms<=to_unsigned(DEFAULT_PERIOD_MS,16);
          else period_ms<=unsigned(sub_period);end if;
        elsif keep/=0 then keep<=keep-1;end if;
        if ms_pre=MS_CYCLES-1 then
          ms_pre<=0;
          if ms_count/=x"ffff" then ms_count<=ms_count+1;end if;
        else ms_pre<=ms_pre+1;end if;
        case state is
          when S_IDLE =>
            if keep/=0 and ms_count>=period_ms then
              ms_count<=(others=>'0');ms_pre<=0;line_no<=(others=>'0');
              line_addr<=unsigned(FB_BASE);state<=S_WAIT;
            end if;
          when S_WAIT =>
            if keep=0 then state<=S_IDLE;
            elsif sq_full='0' then word_idx<=(others=>'0');state<=S_HDR;end if;
          when S_HDR =>
            w:=to_integer(word_idx(3 downto 0));
            if w>HDR_WORDS-1 then w:=HDR_WORDS-1;end if;
            sw_en<='1';sw_addr<=slot&std_logic_vector(word_idx);
            sw_data<=hdr(4*w+3)&hdr(4*w+2)&hdr(4*w+1)&hdr(4*w);
            word_idx<=word_idx+1;
            if w=HDR_WORDS-1 then burst<=0;state<=S_AR;end if;
          when S_AR =>
            if m_axi_arready='1' then phase<='0';state<=S_R;end if;
          when S_R =>
            if phase='0' then
              if m_axi_rvalid='1' then
                sw_en<='1';sw_addr<=slot&std_logic_vector(word_idx);sw_data<=m_axi_rdata(31 downto 0);
                high<=m_axi_rdata(63 downto 32);last<=m_axi_rlast;word_idx<=word_idx+1;phase<='1';
              end if;
            else
              sw_en<='1';sw_addr<=slot&std_logic_vector(word_idx);sw_data<=high;
              word_idx<=word_idx+1;phase<='0';
              if last='1' then
                if burst=BURSTS-1 then state<=S_PUSH;
                else burst<=burst+1;state<=S_AR;end if;
              end if;
            end if;
          when S_PUSH =>
            sq_push<='1';slot<=not slot;state<=S_GAP;
          when S_GAP =>
            if line_no=HEIGHT-1 then
              frame_no<=frame_no+1;state<=S_IDLE;
            else
              line_no<=line_no+1;line_addr<=line_addr+STRIDE;state<=S_WAIT;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
