-- Native-to-AXI4 bridge: burst line fills, posted RAM writes.
-- Reads: one AR at a time. A request with req_burst set (a cache line fill
-- starting at the line base) becomes one INCR burst of BURST_LEN words; every
-- beat completes the native request once (req_ready), the last with req_last.
-- An error beat ends the native transfer (req_error, req_last); the remaining
-- beats are drained without being reported.
-- Writes inside POST_BASE/POST_MASK (normal RAM) are posted: the native write
-- completes once AW and W are accepted, and up to 15 may await B. Their B
-- responses are drained in order; an error there cannot be reported. Every
-- other write waits for its own B, so device writes keep precise errors.
-- Reads and unposted writes start only when no posted write is outstanding:
-- AXI does not order reads against writes, so this keeps read-after-write and
-- device ordering. Independent AW/W handshakes; payloads held until accepted.
-- A write with req_burst set (a write-combining line flush, RAM only) is one
-- INCR burst of BURST_LEN beats: AW first, then each W beat comes straight
-- from the requester and completes it once (req_last on the last); it is
-- always posted.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
entity rv32_axi_bridge is
  generic(BURST_LEN:positive:=4;
    POST_BASE:std_logic_vector(31 downto 0):=x"08000000";
    POST_MASK:std_logic_vector(31 downto 0):=x"f8000000");
  port(clk,resetn : in std_logic;
    req_valid,req_write : in std_logic;req_addr,req_wdata : in std_logic_vector(31 downto 0);req_wstrb : in std_logic_vector(3 downto 0);
    req_ready : out std_logic;req_rdata : out std_logic_vector(31 downto 0);req_error : out std_logic;
    m_axi_awaddr : out std_logic_vector(31 downto 0);m_axi_awprot : out std_logic_vector(2 downto 0);
    m_axi_awvalid : out std_logic;m_axi_awready : in std_logic;
    m_axi_wdata : out std_logic_vector(31 downto 0);m_axi_wstrb : out std_logic_vector(3 downto 0);
    m_axi_wvalid : out std_logic;m_axi_wready : in std_logic;
    m_axi_bresp : in std_logic_vector(1 downto 0);m_axi_bvalid : in std_logic;m_axi_bready : out std_logic;
    m_axi_araddr : out std_logic_vector(31 downto 0);m_axi_arprot : out std_logic_vector(2 downto 0);
    m_axi_arvalid : out std_logic;m_axi_arready : in std_logic;
    m_axi_rdata : in std_logic_vector(31 downto 0);m_axi_rresp : in std_logic_vector(1 downto 0);
    m_axi_rvalid : in std_logic;m_axi_rready : out std_logic;
    req_burst : in std_logic:='0';req_last : out std_logic;
    m_axi_arlen : out std_logic_vector(7 downto 0);m_axi_arsize : out std_logic_vector(2 downto 0);
    m_axi_arburst : out std_logic_vector(1 downto 0);m_axi_rlast : in std_logic:='1';
    m_axi_awlen : out std_logic_vector(7 downto 0);m_axi_awsize : out std_logic_vector(2 downto 0);
    m_axi_awburst : out std_logic_vector(1 downto 0);m_axi_wlast : out std_logic);
  attribute X_INTERFACE_INFO : string;
  attribute X_INTERFACE_PARAMETER : string;
  attribute X_INTERFACE_INFO of clk : signal is "xilinx.com:signal:clock:1.0 clk CLK";
  attribute X_INTERFACE_PARAMETER of clk : signal is "ASSOCIATED_BUSIF M_AXI:ASSOCIATED_RESET resetn";
  attribute X_INTERFACE_INFO of resetn : signal is "xilinx.com:signal:reset:1.0 resetn RST";
  attribute X_INTERFACE_PARAMETER of resetn : signal is "POLARITY ACTIVE_LOW";
end entity;
architecture rtl of rv32_axi_bridge is
  type state_t is (IDLE,READING,WRITING,POSTING,BURSTING);
  signal wbeat : natural range 0 to BURST_LEN-1 := 0;
  signal burst_beat : std_logic;
  signal state : state_t := IDLE;
  signal pending : unsigned(3 downto 0) := (others=>'0');
  signal drain : std_logic := '0';
  signal posted_ready,read_beat,b_done,write_done : std_logic;
  signal w_single : std_logic := '0';
  signal w_data : std_logic_vector(31 downto 0) := (others=>'0');
  signal w_strb : std_logic_vector(3 downto 0) := (others=>'0');
  function flag_b(b:boolean) return std_logic is begin if b then return '1';else return '0';end if;end;
  function in_region(a,base,mask:std_logic_vector(31 downto 0)) return boolean is
  begin return (a and mask)=(base and mask);end;
begin
  m_axi_awprot<="000";m_axi_arprot<="000";
  m_axi_arsize<="010";m_axi_arburst<="01";
  m_axi_awsize<="010";m_axi_awburst<="01";
  -- Burst W beats follow AW and carry the requester's current word.
  m_axi_wvalid<=w_single when state/=BURSTING else flag_b(m_axi_awvalid='0' and req_valid='1');
  m_axi_wdata<=w_data when state/=BURSTING else req_wdata;
  m_axi_wstrb<=w_strb when state/=BURSTING else req_wstrb;
  m_axi_wlast<='1' when state/=BURSTING or wbeat=BURST_LEN-1 else '0';
  burst_beat<='1' when state=BURSTING and m_axi_awvalid='0' and req_valid='1' and m_axi_wready='1' else '0';
  m_axi_rready<='1' when state=READING and m_axi_arvalid='0' else '0';
  -- While posted writes are outstanding no other write is in flight, so every
  -- B then belongs to a posted write; an unposted write is alone.
  m_axi_bready<='1' when pending/=0 or (state=WRITING and m_axi_awvalid='0' and w_single='0') else '0';
  read_beat<=m_axi_rready and m_axi_rvalid;
  b_done<=m_axi_bready and m_axi_bvalid;
  posted_ready<='1' when state=POSTING and m_axi_awvalid='0' and w_single='0' else '0';
  write_done<=b_done when state=WRITING else '0';
  req_ready<=(read_beat and not drain) or write_done or posted_ready or burst_beat;
  req_rdata<=m_axi_rdata;
  req_error<='1' when (state=READING and m_axi_rresp/="00") or (state=WRITING and m_axi_bresp/="00") else '0';
  req_last<='0' when (state=READING and m_axi_rlast='0' and m_axi_rresp="00") or
    (state=BURSTING and wbeat/=BURST_LEN-1) else '1';
  process(clk)
    variable count:unsigned(3 downto 0);
  begin
    if rising_edge(clk) then
      if resetn='0' then
        state<=IDLE;m_axi_awvalid<='0';w_single<='0';m_axi_arvalid<='0';pending<=(others=>'0');drain<='0';
        m_axi_awaddr<=(others=>'0');w_data<=(others=>'0');w_strb<=(others=>'0');m_axi_araddr<=(others=>'0');
        m_axi_arlen<=(others=>'0');m_axi_awlen<=(others=>'0');wbeat<=0;
      else
        if m_axi_awvalid='1' and m_axi_awready='1' then m_axi_awvalid<='0';end if;
        if w_single='1' and m_axi_wready='1' and state/=BURSTING then w_single<='0';end if;
        if m_axi_arvalid='1' and m_axi_arready='1' then m_axi_arvalid<='0';end if;
        count:=pending;
        if posted_ready='1' or (burst_beat='1' and wbeat=BURST_LEN-1) then count:=count+1;end if;
        if b_done='1' and pending/=0 then count:=count-1;end if;
        pending<=count;
        case state is
          when IDLE => if req_valid='1' then
            if req_write='1' and req_burst='1' then
              if pending/=15 then
                state<=BURSTING;wbeat<=0;m_axi_awvalid<='1';m_axi_awaddr<=req_addr;
                m_axi_awlen<=std_logic_vector(to_unsigned(BURST_LEN-1,8));
              end if;
            elsif req_write='1' then
              if in_region(req_addr,POST_BASE,POST_MASK) then
                if pending/=15 then state<=POSTING;end if;
              elsif pending=0 then state<=WRITING;end if;
              if (in_region(req_addr,POST_BASE,POST_MASK) and pending/=15) or pending=0 then
                m_axi_awvalid<='1';m_axi_awaddr<=req_addr;m_axi_awlen<=x"00";
                w_single<='1';w_data<=req_wdata;w_strb<=req_wstrb;
              end if;
            elsif pending=0 then
              state<=READING;m_axi_arvalid<='1';m_axi_araddr<=req_addr;drain<='0';
              if req_burst='1' then m_axi_arlen<=std_logic_vector(to_unsigned(BURST_LEN-1,8));
              else m_axi_arlen<=x"00";end if;
            end if;
          end if;
          when READING => if read_beat='1' then
            if m_axi_rresp/="00" then drain<='1';end if;
            if m_axi_rlast='1' then state<=IDLE;drain<='0';end if;
          end if;
          when WRITING => if b_done='1' then state<=IDLE;end if;
          when POSTING => if posted_ready='1' then state<=IDLE;end if;
          when BURSTING => if burst_beat='1' then
            if wbeat=BURST_LEN-1 then state<=IDLE;else wbeat<=wbeat+1;end if;
          end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
