-- Structural AXI4-Lite boundary; VHDL-93 for Vivado module references.
library ieee;
use ieee.std_logic_1164.all;
entity rv32_clint_axi is
  generic(CLK_HZ:positive:=50000000;TIME_HZ:positive:=1000000);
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
    irq_msip : out std_logic;
    irq_mtip : out std_logic;
    time_value : out std_logic_vector(63 downto 0));
  attribute X_INTERFACE_INFO:string;
  attribute X_INTERFACE_PARAMETER:string;
  attribute X_INTERFACE_INFO of clk:signal is "xilinx.com:signal:clock:1.0 clk CLK";
  attribute X_INTERFACE_PARAMETER of clk:signal is "ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET resetn";
  attribute X_INTERFACE_INFO of resetn:signal is "xilinx.com:signal:reset:1.0 resetn RST";
  attribute X_INTERFACE_PARAMETER of resetn:signal is "POLARITY ACTIVE_LOW";
  attribute X_INTERFACE_PARAMETER of s_axi_awaddr:signal is "PROTOCOL AXI4LITE, DATA_WIDTH 32, ADDR_WIDTH 32";
end entity;
architecture structural of rv32_clint_axi is
  signal v,w:std_logic;signal a,d,q:std_logic_vector(31 downto 0);signal st:std_logic_vector(3 downto 0);
begin
  endpoint:entity work.rv32_axi_regs port map(clk=>clk,resetn=>resetn,
    s_axi_awaddr=>s_axi_awaddr,
    s_axi_awprot=>s_axi_awprot,
    s_axi_awvalid=>s_axi_awvalid,
    s_axi_awready=>s_axi_awready,
    s_axi_wdata=>s_axi_wdata,
    s_axi_wstrb=>s_axi_wstrb,
    s_axi_wvalid=>s_axi_wvalid,
    s_axi_wready=>s_axi_wready,
    s_axi_bresp=>s_axi_bresp,
    s_axi_bvalid=>s_axi_bvalid,
    s_axi_bready=>s_axi_bready,
    s_axi_araddr=>s_axi_araddr,
    s_axi_arprot=>s_axi_arprot,
    s_axi_arvalid=>s_axi_arvalid,
    s_axi_arready=>s_axi_arready,
    s_axi_rdata=>s_axi_rdata,
    s_axi_rresp=>s_axi_rresp,
    s_axi_rvalid=>s_axi_rvalid,
    s_axi_rready=>s_axi_rready,
    reg_valid=>v,reg_write=>w,reg_addr=>a,reg_wdata=>d,reg_wstrb=>st,reg_rdata=>q);
  registers:entity work.rv32_clint generic map(CLK_HZ=>CLK_HZ,TIME_HZ=>TIME_HZ) port map(clk,resetn,v,w,a,d,st,q,irq_msip,irq_mtip,time_value);
end architecture;
