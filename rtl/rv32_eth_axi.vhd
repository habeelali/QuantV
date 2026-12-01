-- Structural AXI4-Lite boundary of the Ethernet MAC; VHDL-93 for
-- Vivado module references. MII pins connect to the board's IP101GA PHY.
-- M_AXI (64-bit, read-only) feeds rv32_fb_stream (STREAM_ENABLE), which sends the
-- framebuffer out of the MAC as UDP; without it M_AXI stays idle.
library ieee;
use ieee.std_logic_1164.all;
entity rv32_eth_axi is
  generic(STREAM_ENABLE : boolean := false);
  port(clk : in std_logic;
    resetn : in std_logic;
    s_axi_awaddr : in std_logic_vector(31 downto 0);
    s_axi_awprot : in std_logic_vector(2 downto 0);
    s_axi_awvalid : in std_logic;
    s_axi_awready : out std_logic;
    s_axi_wdata : in std_logic_vector(31 downto 0);
    s_axi_wstrb : in std_logic_vector(3 downto 0);
    s_axi_wvalid : in std_logic;
    s_axi_wready : out std_logic;
    s_axi_bresp : out std_logic_vector(1 downto 0);
    s_axi_bvalid : out std_logic;
    s_axi_bready : in std_logic;
    s_axi_araddr : in std_logic_vector(31 downto 0);
    s_axi_arprot : in std_logic_vector(2 downto 0);
    s_axi_arvalid : in std_logic;
    s_axi_arready : out std_logic;
    s_axi_rdata : out std_logic_vector(31 downto 0);
    s_axi_rresp : out std_logic_vector(1 downto 0);
    s_axi_rvalid : out std_logic;
    s_axi_rready : in std_logic;
    irq : out std_logic;
    mii_rx_clk : in std_logic;
    mii_rx_dv : in std_logic;
    mii_rxd : in std_logic_vector(3 downto 0);
    mii_tx_clk : in std_logic;
    mii_tx_en : out std_logic;
    mii_txd : out std_logic_vector(3 downto 0);
    m_axi_araddr : out std_logic_vector(31 downto 0);
    m_axi_arlen : out std_logic_vector(7 downto 0);
    m_axi_arsize : out std_logic_vector(2 downto 0);
    m_axi_arburst : out std_logic_vector(1 downto 0);
    m_axi_arcache : out std_logic_vector(3 downto 0);
    m_axi_arprot : out std_logic_vector(2 downto 0);
    m_axi_arvalid : out std_logic;
    m_axi_arready : in std_logic := '0';
    m_axi_rdata : in std_logic_vector(63 downto 0) := (others => '0');
    m_axi_rresp : in std_logic_vector(1 downto 0) := "00";
    m_axi_rlast : in std_logic := '0';
    m_axi_rvalid : in std_logic := '0';
    m_axi_rready : out std_logic);
  attribute X_INTERFACE_INFO:string;
  attribute X_INTERFACE_PARAMETER:string;
  attribute X_INTERFACE_INFO of clk:signal is "xilinx.com:signal:clock:1.0 clk CLK";
  attribute X_INTERFACE_PARAMETER of clk:signal is "ASSOCIATED_BUSIF S_AXI:M_AXI, ASSOCIATED_RESET resetn";
  attribute X_INTERFACE_INFO of resetn:signal is "xilinx.com:signal:reset:1.0 resetn RST";
  attribute X_INTERFACE_PARAMETER of resetn:signal is "POLARITY ACTIVE_LOW";
  attribute X_INTERFACE_PARAMETER of s_axi_awaddr:signal is "PROTOCOL AXI4LITE, DATA_WIDTH 32, ADDR_WIDTH 32";
  attribute X_INTERFACE_PARAMETER of m_axi_araddr:signal is "PROTOCOL AXI4, DATA_WIDTH 64, ADDR_WIDTH 32, READ_WRITE_MODE READ_ONLY, MAX_BURST_LENGTH 16, NUM_READ_OUTSTANDING 1, NUM_WRITE_OUTSTANDING 0";
  attribute X_INTERFACE_INFO of mii_rx_clk:signal is "xilinx.com:signal:clock:1.0 mii_rx_clk CLK";
  attribute X_INTERFACE_PARAMETER of mii_rx_clk:signal is "FREQ_HZ 25000000";
  attribute X_INTERFACE_INFO of mii_tx_clk:signal is "xilinx.com:signal:clock:1.0 mii_tx_clk CLK";
  attribute X_INTERFACE_PARAMETER of mii_tx_clk:signal is "FREQ_HZ 25000000";
  attribute X_INTERFACE_INFO of irq:signal is "xilinx.com:signal:interrupt:1.0 irq INTERRUPT";
  attribute X_INTERFACE_PARAMETER of irq:signal is "SENSITIVITY LEVEL_HIGH";
end entity;
architecture structural of rv32_eth_axi is
  signal v,w,r:std_logic;signal a,d,q:std_logic_vector(31 downto 0);signal st:std_logic_vector(3 downto 0);
  signal sw_en,sq_push,sq_full,sub_t:std_logic;signal sw_addr:std_logic_vector(9 downto 0);
  signal sw_data,sub_board_ip,sub_pc_ip:std_logic_vector(31 downto 0);signal sq_length:std_logic_vector(10 downto 0);
  signal sub_board_mac,sub_pc_mac:std_logic_vector(47 downto 0);signal sub_pc_port,sub_period:std_logic_vector(15 downto 0);
begin
  endpoint:entity work.rv32_axi_native port map(clk=>clk,resetn=>resetn,
    s_axi_awaddr=>s_axi_awaddr,s_axi_awvalid=>s_axi_awvalid,s_axi_awready=>s_axi_awready,
    s_axi_wdata=>s_axi_wdata,s_axi_wstrb=>s_axi_wstrb,s_axi_wvalid=>s_axi_wvalid,s_axi_wready=>s_axi_wready,
    s_axi_bresp=>s_axi_bresp,s_axi_bvalid=>s_axi_bvalid,s_axi_bready=>s_axi_bready,
    s_axi_araddr=>s_axi_araddr,s_axi_arvalid=>s_axi_arvalid,s_axi_arready=>s_axi_arready,
    s_axi_rdata=>s_axi_rdata,s_axi_rresp=>s_axi_rresp,s_axi_rvalid=>s_axi_rvalid,s_axi_rready=>s_axi_rready,
    req_valid=>v,req_write=>w,req_addr=>a,req_wdata=>d,req_wstrb=>st,req_ready=>r,req_rdata=>q);
  mac:entity work.rv32_eth_mac port map(clk=>clk,resetn=>resetn,
    req_valid=>v,req_write=>w,req_addr=>a,req_wdata=>d,req_wstrb=>st,req_ready=>r,req_rdata=>q,irq=>irq,
    mii_rx_clk=>mii_rx_clk,mii_rx_dv=>mii_rx_dv,mii_rxd=>mii_rxd,
    mii_tx_clk=>mii_tx_clk,mii_tx_en=>mii_tx_en,mii_txd=>mii_txd,
    sw_en=>sw_en,sw_addr=>sw_addr,sw_data=>sw_data,sq_push=>sq_push,sq_length=>sq_length,sq_full=>sq_full,
    sub_t=>sub_t,sub_board_mac=>sub_board_mac,sub_pc_mac=>sub_pc_mac,sub_board_ip=>sub_board_ip,
    sub_pc_ip=>sub_pc_ip,sub_pc_port=>sub_pc_port,sub_period=>sub_period);
  streamer:if STREAM_ENABLE generate
  stream:entity work.rv32_fb_stream port map(clk=>clk,resetn=>resetn,
    m_axi_araddr=>m_axi_araddr,m_axi_arlen=>m_axi_arlen,m_axi_arsize=>m_axi_arsize,m_axi_arburst=>m_axi_arburst,
    m_axi_arcache=>m_axi_arcache,m_axi_arprot=>m_axi_arprot,m_axi_arvalid=>m_axi_arvalid,m_axi_arready=>m_axi_arready,
    m_axi_rdata=>m_axi_rdata,m_axi_rresp=>m_axi_rresp,m_axi_rlast=>m_axi_rlast,m_axi_rvalid=>m_axi_rvalid,
    m_axi_rready=>m_axi_rready,
    sw_en=>sw_en,sw_addr=>sw_addr,sw_data=>sw_data,sq_push=>sq_push,sq_length=>sq_length,sq_full=>sq_full,
    sub_t=>sub_t,sub_board_mac=>sub_board_mac,sub_pc_mac=>sub_pc_mac,sub_board_ip=>sub_board_ip,
    sub_pc_ip=>sub_pc_ip,sub_pc_port=>sub_pc_port,sub_period=>sub_period);
  end generate;
  no_streamer:if not STREAM_ENABLE generate
    sw_en<='0';sw_addr<=(others=>'0');sw_data<=(others=>'0');sq_push<='0';sq_length<=(others=>'0');
    m_axi_araddr<=(others=>'0');m_axi_arlen<=(others=>'0');m_axi_arsize<="011";m_axi_arburst<="01";
    m_axi_arcache<="0011";m_axi_arprot<="000";m_axi_arvalid<='0';m_axi_rready<='0';
  end generate;
end architecture;
