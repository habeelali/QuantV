-- 10/100 MII Ethernet MAC with packet slots in block RAM. Register
-- layout follows the LiteEth "mac" CSRs (32-bit registers) and slot buffer
-- convention, so Linux's in-tree liteeth driver runs it unmodified.
--
-- Offsets inside the 64 KB window: CSRs at 0x0000, buffer at 0x8000
-- (RX_SLOTS receive slots of 2 KB, then 2 transmit slots of 2 KB).
-- Receive (writer): frames are checked (SFD, CRC, 64..1522+ bytes) and handed
-- over without FCS; writing 1 to WRITER_EV_PENDING releases the oldest slot.
-- Transmit (reader): READER_START queues (READER_SLOT, READER_LENGTH); frames
-- are padded to 60 bytes, get preamble/FCS, then a 96-bit-time gap.
-- MII receive/transmit logic runs on the PHY clocks; slot ownership crosses
-- domains as Gray-coded pointers, error events as toggles.
-- Bus side: one held request, ready on the second cycle (block-RAM read).
--
-- Second transmit source (rv32_fb_stream): two more 2 KB slots in their own
-- block RAM, written on the bus clock through sw_* and queued with sq_push
-- (slot = queue position, alternating 0/1). When both sources have a frame
-- ready, the transmitter alternates between them, so neither starves.
-- Receive snoop: a valid frame that is IPv4/UDP to port 5004 with payload
-- "RVFB" is a stream subscription; its addresses are published on sub_* with
-- a toggle (sub_t). The frame is still handed to software as usual.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_eth_mac is
  port(clk,resetn:in std_logic;
    req_valid,req_write:in std_logic;req_addr,req_wdata:in word_t;req_wstrb:in std_logic_vector(3 downto 0);
    req_ready:out std_logic;req_rdata:out word_t;
    irq:out std_logic;
    mii_rx_clk,mii_rx_dv:in std_logic;mii_rxd:in std_logic_vector(3 downto 0);
    mii_tx_clk:in std_logic;mii_tx_en:out std_logic;mii_txd:out std_logic_vector(3 downto 0);
    sw_en:in std_logic:='0';sw_addr:in std_logic_vector(9 downto 0):=(others=>'0');sw_data:in word_t:=(others=>'0');
    sq_push:in std_logic:='0';sq_length:in std_logic_vector(10 downto 0):=(others=>'0');sq_full:out std_logic;
    sub_t:out std_logic;sub_board_mac,sub_pc_mac:out std_logic_vector(47 downto 0);
    sub_board_ip,sub_pc_ip:out std_logic_vector(31 downto 0);sub_pc_port,sub_period:out std_logic_vector(15 downto 0));
end entity;
architecture rtl of rv32_eth_mac is
  constant RX_SLOTS:positive:=4;
  constant SLOT_WORDS:positive:=512;
  type ram_t is array(natural range <>) of word_t;
  type lengths_t is array(natural range <>) of unsigned(10 downto 0);
  function gray(b:unsigned) return unsigned is begin return b xor shift_right(b,1);end;
  function binary(g:unsigned) return unsigned is
    variable b:unsigned(g'range);
  begin
    b(g'high):=g(g'high);
    for i in g'high-1 downto g'low loop b(i):=b(i+1) xor g(i);end loop;
    return b;
  end;
  -- Reflected CRC-32 (0xEDB88320), one MII nibble, least significant bit first.
  function crc_nibble(c:std_logic_vector(31 downto 0);d:std_logic_vector(3 downto 0)) return std_logic_vector is
    variable r:std_logic_vector(31 downto 0):=c;
  begin
    for i in 0 to 3 loop
      if (r(0) xor d(i))='1' then r:=('0'&r(31 downto 1)) xor x"edb88320";
      else r:='0'&r(31 downto 1);end if;
    end loop;
    return r;
  end;
  constant CRC_RESIDUE:std_logic_vector(31 downto 0):=x"debb20e3";
  signal rx_ram:ram_t(0 to RX_SLOTS*SLOT_WORDS-1);
  signal tx_ram:ram_t(0 to 2*SLOT_WORDS-1);
  signal stx_ram:ram_t(0 to 2*SLOT_WORDS-1);
  -- Stream queue (bus domain writer, transmit domain reader).
  signal s_wbin,s_wgray,s_rgray_s1,s_rgray_s2:unsigned(1 downto 0):=(others=>'0');
  signal s_lengths:lengths_t(0 to 1):=(others=>(others=>'0'));
  signal s_rbin,s_rgray,s_wgray_s1,s_wgray_s2:unsigned(1 downto 0):=(others=>'0');
  signal tx_src,last_src:std_logic:='0';
  signal stx_q:word_t:=(others=>'0');
  -- Receive snoop for stream subscriptions.
  signal sn_ok,sn_t:std_logic:='0';
  signal sn_bmac,sn_pmac,hd_bmac,hd_pmac:std_logic_vector(47 downto 0):=(others=>'0');
  signal sn_bip,sn_pip,hd_bip,hd_pip:std_logic_vector(31 downto 0):=(others=>'0');
  signal sn_port,sn_period,hd_port,hd_period:std_logic_vector(15 downto 0):=(others=>'0');
  -- Bus domain.
  signal busy,writer_enable,reader_enable,reader_pending,irq_reg:std_logic:='0';
  signal rx_rbin:unsigned(2 downto 0):=(others=>'0');
  signal rx_rgray:unsigned(2 downto 0):=(others=>'0');
  signal rx_wgray_s1,rx_wgray_s2:unsigned(2 downto 0):=(others=>'0');
  signal tx_wbin,tx_wgray,tx_rgray_s1,tx_rgray_s2,tx_rbin_seen:unsigned(1 downto 0):=(others=>'0');
  signal tx_slots:std_logic_vector(1 downto 0):="00";
  signal tx_lengths:lengths_t(0 to 1):=(others=>(others=>'0'));
  signal reader_slot:std_logic:='0';
  signal reader_length:unsigned(10 downto 0):=(others=>'0');
  signal rx_err_s,crc_err_s:std_logic_vector(2 downto 0):="000";
  signal writer_errors,crc_errors:unsigned(31 downto 0):=(others=>'0');
  signal csr_q,rx_q:word_t:=(others=>'0');
  signal from_rx:std_logic:='0';
  signal available,tx_full:std_logic;
  signal tx_level:unsigned(1 downto 0);
  -- Receive domain.
  type rx_state_t is (R_IDLE,R_PREAMBLE,R_DATA,R_DROP);
  signal rx_state:rx_state_t:=R_IDLE;
  signal rx_reset:std_logic_vector(1 downto 0):="11";
  signal rx_dv:std_logic:='0';signal rxd:std_logic_vector(3 downto 0):=x"0";
  signal rx_low:std_logic_vector(3 downto 0):=x"0";signal rx_phase:std_logic:='0';
  signal rx_count:unsigned(11 downto 0):=(others=>'0');
  signal rx_crc:std_logic_vector(31 downto 0):=(others=>'1');
  signal rx_wbin,rx_wgray,rx_rgray_s1,rx_rgray_s2:unsigned(2 downto 0):=(others=>'0');
  signal rx_lengths:lengths_t(0 to RX_SLOTS-1):=(others=>(others=>'0'));
  signal rx_we:std_logic:='0';signal rx_lane:unsigned(1 downto 0):="00";
  signal rx_waddr:unsigned(10 downto 0):=(others=>'0');signal rx_byte:std_logic_vector(7 downto 0):=x"00";
  signal rx_err_t,crc_err_t:std_logic:='0';
  -- Transmit domain.
  type tx_state_t is (T_IDLE,T_PREAMBLE,T_DATA,T_FCS,T_GAP);
  signal tx_state:tx_state_t:=T_IDLE;
  signal tx_reset:std_logic_vector(1 downto 0):="11";
  signal tx_rbin,tx_rgray,tx_wgray_s1,tx_wgray_s2:unsigned(1 downto 0):=(others=>'0');
  signal tx_slot,tx_phase:std_logic:='0';
  signal tx_length,tx_end,tx_index:unsigned(10 downto 0):=(others=>'0');
  signal tx_count:unsigned(4 downto 0):=(others=>'0');
  signal tx_crc,tx_fcs:std_logic_vector(31 downto 0):=(others=>'1');
  signal tx_q:word_t:=(others=>'0');
  signal tx_raddr:unsigned(9 downto 0);
  signal tx_en_reg:std_logic:='0';signal txd_reg:std_logic_vector(3 downto 0):=x"0";
  attribute ASYNC_REG:string;
  attribute ASYNC_REG of rx_wgray_s1,rx_wgray_s2,tx_rgray_s1,tx_rgray_s2,rx_rgray_s1,rx_rgray_s2,
    tx_wgray_s1,tx_wgray_s2,rx_reset,tx_reset,s_rgray_s1,s_rgray_s2,s_wgray_s1,s_wgray_s2:signal is "TRUE";
begin
  ---------------------------------------------------------------------------
  -- Bus domain: CSRs, slot queues, buffer access.
  ---------------------------------------------------------------------------
  available<=flag(binary(rx_wgray_s2)/=rx_rbin);
  tx_level<=tx_wbin-binary(tx_rgray_s2);
  tx_full<=tx_level(1);
  irq<=irq_reg;
  sub_t<=sn_t;sub_board_mac<=hd_bmac;sub_pc_mac<=hd_pmac;sub_board_ip<=hd_bip;sub_pc_ip<=hd_pip;
  sub_pc_port<=hd_port;sub_period<=hd_period;
  sq_full<=flag(s_wbin-binary(s_rgray_s2)=2);
  -- Stream slots: written by the streamer on the bus clock.
  process(clk)
  begin
    if rising_edge(clk) then
      if sw_en='1' then stx_ram(to_integer(unsigned(sw_addr)))<=sw_data;end if;
      if resetn='0' then
        s_wbin<=(others=>'0');s_wgray<=(others=>'0');s_rgray_s1<=(others=>'0');s_rgray_s2<=(others=>'0');
      else
        s_rgray_s1<=s_rgray;s_rgray_s2<=s_rgray_s1;
        if sq_push='1' and s_wbin-binary(s_rgray_s2)/=2 then
          s_lengths(to_integer(s_wbin(0 downto 0)))<=unsigned(sq_length);
          s_wbin<=s_wbin+1;s_wgray<=gray(s_wbin+1);
        end if;
      end if;
    end if;
  end process;
  req_ready<=busy;
  req_rdata<=rx_q when from_rx='1' else csr_q;
  process(clk)
    variable offset:unsigned(15 downto 0);variable index:natural range 0 to 63;
    variable v:word_t;variable rbin:unsigned(2 downto 0);variable twbin:unsigned(1 downto 0);
  begin
    if rising_edge(clk) then
      rx_q<=rx_ram(to_integer(unsigned(req_addr(12 downto 2))));
      if req_valid='1' and req_write='1' and busy='0' and req_addr(15 downto 12)="1010" then
        for lane in 0 to 3 loop
          if req_wstrb(lane)='1' then
            tx_ram(to_integer(unsigned(req_addr(11 downto 2))))(8*lane+7 downto 8*lane)<=req_wdata(8*lane+7 downto 8*lane);
          end if;
        end loop;
      end if;
      if resetn='0' then
        busy<='0';writer_enable<='0';reader_enable<='0';reader_pending<='0';irq_reg<='0';
        rx_rbin<=(others=>'0');rx_rgray<=(others=>'0');rx_wgray_s1<=(others=>'0');rx_wgray_s2<=(others=>'0');
        tx_wbin<=(others=>'0');tx_wgray<=(others=>'0');tx_rgray_s1<=(others=>'0');tx_rgray_s2<=(others=>'0');
        tx_rbin_seen<=(others=>'0');reader_slot<='0';reader_length<=(others=>'0');
        rx_err_s<="000";crc_err_s<="000";writer_errors<=(others=>'0');crc_errors<=(others=>'0');
        csr_q<=(others=>'0');from_rx<='0';
      else
        rx_wgray_s1<=rx_wgray;rx_wgray_s2<=rx_wgray_s1;
        tx_rgray_s1<=tx_rgray;tx_rgray_s2<=tx_rgray_s1;
        rx_err_s<=rx_err_s(1 downto 0)&rx_err_t;crc_err_s<=crc_err_s(1 downto 0)&crc_err_t;
        if (rx_err_s(2) xor rx_err_s(1))='1' then writer_errors<=writer_errors+1;end if;
        if (crc_err_s(2) xor crc_err_s(1))='1' then crc_errors<=crc_errors+1;end if;
        -- Each completed transmission raises the reader "done" event.
        if binary(tx_rgray_s2)/=tx_rbin_seen then reader_pending<='1';tx_rbin_seen<=binary(tx_rgray_s2);end if;
        rbin:=rx_rbin;twbin:=tx_wbin;
        busy<=req_valid and not busy;
        if req_valid='1' and busy='0' then
          offset:=unsigned(req_addr(15 downto 0));index:=to_integer(offset(7 downto 2));
          from_rx<=flag(offset(15 downto 13)="100");
          v:=(others=>'0');
          case index is
            when 0 => v(1 downto 0):=std_logic_vector(rx_rbin(1 downto 0));
            when 1 => v(10 downto 0):=std_logic_vector(rx_lengths(to_integer(rx_rbin(1 downto 0))));
            when 2 => v:=std_logic_vector(writer_errors);
            when 3 | 4 => v(0):=available;
            when 5 => v(0):=writer_enable;
            when 7 => v(0):=not tx_full;
            when 8 => v(1 downto 0):=std_logic_vector(tx_level);
            when 9 => v(0):=reader_slot;
            when 10 => v(10 downto 0):=std_logic_vector(reader_length);
            when 12 => v(0):=reader_pending;
            when 13 => v(0):=reader_enable;
            when 14 => v(0):='1'; -- preamble/CRC handled in hardware
            when 16 => v:=std_logic_vector(crc_errors);
            when others => null;
          end case;
          if offset(15)='1' then v:=(others=>'0');end if;
          csr_q<=v;
          if req_write='1' and offset(15)='0' and req_wstrb(0)='1' then
            case index is
              when 4 => if req_wdata(0)='1' and available='1' then rbin:=rx_rbin+1;end if;
              when 5 => writer_enable<=req_wdata(0);
              when 6 =>
                if tx_full='0' then
                  tx_slots(to_integer(tx_wbin(0 downto 0)))<=reader_slot;
                  tx_lengths(to_integer(tx_wbin(0 downto 0)))<=reader_length;
                  twbin:=tx_wbin+1;
                end if;
              when 9 => reader_slot<=req_wdata(0);
              when 10 => reader_length<=unsigned(req_wdata(10 downto 0));
              when 12 => if req_wdata(0)='1' then reader_pending<='0';end if;
              when 13 => reader_enable<=req_wdata(0);
              when others => null;
            end case;
            -- READER_LENGTH is written with a 16-bit store by the driver.
            if index=10 and req_wstrb(1)='1' then
              reader_length(10 downto 8)<=unsigned(req_wdata(10 downto 8));
            end if;
          end if;
        end if;
        rx_rbin<=rbin;rx_rgray<=gray(rbin);tx_wbin<=twbin;tx_wgray<=gray(twbin);
        irq_reg<=(available and writer_enable) or (reader_pending and reader_enable);
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- Receive domain (PHY RX_CLK).
  ---------------------------------------------------------------------------
  process(mii_rx_clk)
    variable byte:std_logic_vector(7 downto 0);variable slot:unsigned(1 downto 0);
    variable full:boolean;variable rbin:unsigned(2 downto 0);variable i:natural range 0 to 63;
  begin
    if rising_edge(mii_rx_clk) then
      for lane in 0 to 3 loop
        if rx_we='1' and rx_lane=lane then
          rx_ram(to_integer(rx_waddr))(8*lane+7 downto 8*lane)<=rx_byte;
        end if;
      end loop;
      rx_reset<=rx_reset(0)&not resetn;
      rx_dv<=mii_rx_dv;rxd<=mii_rxd;
      rx_rgray_s1<=rx_rgray;rx_rgray_s2<=rx_rgray_s1;
      rx_we<='0';
      if rx_reset(1)='1' then
        rx_state<=R_IDLE;rx_wbin<=(others=>'0');rx_wgray<=(others=>'0');
        rx_rgray_s1<=(others=>'0');rx_rgray_s2<=(others=>'0');
      else
        slot:=rx_wbin(1 downto 0);rbin:=binary(rx_rgray_s2);
        full:=rx_wbin(2)/=rbin(2) and rx_wbin(1 downto 0)=rbin(1 downto 0);
        case rx_state is
          when R_IDLE => if rx_dv='1' then rx_state<=R_PREAMBLE;end if;
          when R_PREAMBLE =>
            if rx_dv='0' then rx_state<=R_IDLE;
            elsif rxd=x"d" then
              if full then rx_state<=R_DROP;rx_err_t<=not rx_err_t;
              else rx_state<=R_DATA;rx_phase<='0';rx_count<=(others=>'0');rx_crc<=(others=>'1');sn_ok<='1';end if;
            elsif rxd/=x"5" then rx_state<=R_DROP;end if;
          when R_DATA =>
            if rx_dv='1' then
              rx_crc<=crc_nibble(rx_crc,rxd);
              if rx_phase='0' then rx_low<=rxd;rx_phase<='1';
              else
                byte:=rxd&rx_low;rx_phase<='0';
                if rx_count<64 then
                  i:=to_integer(rx_count(5 downto 0));
                  case i is
                    when 0 to 5 => sn_bmac(47-8*i downto 40-8*i)<=byte;
                    when 6 to 11 => sn_pmac(95-8*i downto 88-8*i)<=byte;
                    when 12 => if byte/=x"08" then sn_ok<='0';end if;
                    when 13 => if byte/=x"00" then sn_ok<='0';end if;
                    when 14 => if byte/=x"45" then sn_ok<='0';end if;
                    when 23 => if byte/=x"11" then sn_ok<='0';end if;
                    when 26 to 29 => sn_pip(239-8*i downto 232-8*i)<=byte;
                    when 30 to 33 => sn_bip(271-8*i downto 264-8*i)<=byte;
                    when 34 to 35 => sn_port(287-8*i downto 280-8*i)<=byte;
                    when 36 => if byte/=x"13" then sn_ok<='0';end if;
                    when 37 => if byte/=x"8c" then sn_ok<='0';end if;
                    when 42 => if byte/=x"52" then sn_ok<='0';end if;
                    when 43 => if byte/=x"56" then sn_ok<='0';end if;
                    when 44 => if byte/=x"46" then sn_ok<='0';end if;
                    when 45 => if byte/=x"42" then sn_ok<='0';end if;
                    when 46 to 47 => sn_period(383-8*i downto 376-8*i)<=byte;
                    when others => null;
                  end case;
                end if;
                if rx_count<2048 then
                  rx_we<='1';rx_waddr<=slot&rx_count(10 downto 2);rx_lane<=rx_count(1 downto 0);rx_byte<=byte;
                  rx_count<=rx_count+1;
                end if;
              end if;
            else
              rx_state<=R_IDLE;
              if rx_phase='0' and rx_count>=64 and rx_count<2048 and rx_crc=CRC_RESIDUE then
                rx_lengths(to_integer(slot))<=resize(rx_count-4,11);
                rx_wbin<=rx_wbin+1;rx_wgray<=gray(rx_wbin+1);
                if sn_ok='1' and rx_count>=52 then
                  hd_bmac<=sn_bmac;hd_pmac<=sn_pmac;hd_bip<=sn_bip;hd_pip<=sn_pip;
                  hd_port<=sn_port;hd_period<=sn_period;sn_t<=not sn_t;
                end if;
              elsif rx_crc/=CRC_RESIDUE then crc_err_t<=not crc_err_t;
              else rx_err_t<=not rx_err_t;end if;
            end if;
          when R_DROP => if rx_dv='0' then rx_state<=R_IDLE;end if;
        end case;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- Transmit domain (PHY TX_CLK).
  ---------------------------------------------------------------------------
  -- The word holding byte (index+phase) is read one nibble ahead.
  tx_raddr<=tx_slot&resize(shift_right(tx_index+("0000000000"&tx_phase),2),9);
  mii_tx_en<=tx_en_reg;mii_txd<=txd_reg;
  process(mii_tx_clk)
    variable byte:std_logic_vector(7 downto 0);variable nibble:std_logic_vector(3 downto 0);
    variable crc:std_logic_vector(31 downto 0);variable word:word_t;
  begin
    if rising_edge(mii_tx_clk) then
      tx_q<=tx_ram(to_integer(tx_raddr));stx_q<=stx_ram(to_integer(tx_raddr));
      tx_reset<=tx_reset(0)&not resetn;
      tx_wgray_s1<=tx_wgray;tx_wgray_s2<=tx_wgray_s1;s_wgray_s1<=s_wgray;s_wgray_s2<=s_wgray_s1;
      if tx_reset(1)='1' then
        tx_state<=T_IDLE;tx_rbin<=(others=>'0');tx_rgray<=(others=>'0');tx_en_reg<='0';txd_reg<=x"0";
        tx_wgray_s1<=(others=>'0');tx_wgray_s2<=(others=>'0');tx_index<=(others=>'0');tx_phase<='0';
        s_rbin<=(others=>'0');s_rgray<=(others=>'0');s_wgray_s1<=(others=>'0');s_wgray_s2<=(others=>'0');
        tx_src<='0';last_src<='0';
      else
        case tx_state is
          when T_IDLE =>
            tx_en_reg<='0';tx_index<=(others=>'0');tx_phase<='0';tx_count<=(others=>'0');
            -- Alternate between the CPU queue and the stream queue.
            if binary(s_wgray_s2)/=s_rbin and (binary(tx_wgray_s2)=tx_rbin or last_src='0') then
              tx_src<='1';last_src<='1';
              tx_slot<=s_rbin(0);
              tx_length<=s_lengths(to_integer(s_rbin(0 downto 0)));
              if s_lengths(to_integer(s_rbin(0 downto 0)))<60 then tx_end<=to_unsigned(59,11);
              else tx_end<=s_lengths(to_integer(s_rbin(0 downto 0)))-1;end if;
              tx_state<=T_PREAMBLE;
            elsif binary(tx_wgray_s2)/=tx_rbin then
              tx_src<='0';last_src<='0';
              tx_slot<=tx_slots(to_integer(tx_rbin(0 downto 0)));
              tx_length<=tx_lengths(to_integer(tx_rbin(0 downto 0)));
              if tx_lengths(to_integer(tx_rbin(0 downto 0)))<60 then tx_end<=to_unsigned(59,11);
              else tx_end<=tx_lengths(to_integer(tx_rbin(0 downto 0)))-1;end if;
              tx_state<=T_PREAMBLE;
            end if;
          when T_PREAMBLE =>
            tx_en_reg<='1';tx_crc<=(others=>'1');
            if tx_count=15 then txd_reg<=x"d";tx_state<=T_DATA;else txd_reg<=x"5";end if;
            tx_count<=tx_count+1;
          when T_DATA =>
            if tx_src='1' then word:=stx_q;else word:=tx_q;end if;
            byte:=word(8*to_integer(tx_index(1 downto 0))+7 downto 8*to_integer(tx_index(1 downto 0)));
            if tx_index>=tx_length then byte:=x"00";end if;
            if tx_phase='0' then nibble:=byte(3 downto 0);else nibble:=byte(7 downto 4);end if;
            txd_reg<=nibble;crc:=crc_nibble(tx_crc,nibble);tx_crc<=crc;
            tx_phase<=not tx_phase;
            if tx_phase='1' then
              tx_index<=tx_index+1;
              if tx_index=tx_end then tx_state<=T_FCS;tx_fcs<=not crc;tx_count<=(others=>'0');end if;
            end if;
          when T_FCS =>
            txd_reg<=tx_fcs(3 downto 0);tx_fcs<=x"0"&tx_fcs(31 downto 4);
            tx_count<=tx_count+1;
            if tx_count=7 then tx_state<=T_GAP;tx_count<=(others=>'0');end if;
          when T_GAP =>
            tx_en_reg<='0';txd_reg<=x"0";tx_count<=tx_count+1;
            if tx_count=23 then
              tx_state<=T_IDLE;
              if tx_src='1' then s_rbin<=s_rbin+1;s_rgray<=gray(s_rbin+1);
              else tx_rbin<=tx_rbin+1;tx_rgray<=gray(tx_rbin+1);end if;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
