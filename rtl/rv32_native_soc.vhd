-- Fast simulation assembly of the original VHDL CPU/cache/CLINT/PLIC RTL.
-- External memory/UART use native transactions; production BD uses AXI instead.
-- The Ethernet MAC (0x10020000) sits on the native bus; MII/IRQ go to a PHY model.
library ieee;
use ieee.std_logic_1164.all;
use work.rv32_pkg.all;
entity rv32_native_soc is
  port(clk,resetn:in std_logic;
    i_valid:out std_logic;i_addr:out word_t;i_ready:in std_logic;i_rdata:in word_t;i_error:in std_logic;
    d_valid,d_write:out std_logic;d_addr,d_wdata:out word_t;d_wstrb:out std_logic_vector(3 downto 0);
    d_ready:in std_logic;d_rdata:in word_t;d_error:in std_logic;
    irq_sources:in std_logic_vector(7 downto 0);
    eth_irq:out std_logic;
    mii_rx_clk,mii_rx_dv:in std_logic;mii_rxd:in std_logic_vector(3 downto 0);
    mii_tx_clk:in std_logic;mii_tx_en:out std_logic;mii_txd:out std_logic_vector(3 downto 0);
    halted:out std_logic;fault_pc,fault_cause:out word_t;
    retire_valid:out std_logic;retire_pc,retire_insn:out word_t;instret:out std_logic_vector(63 downto 0));
end entity;
architecture structural of rv32_native_soc is
  signal iv,ir,ie,dv,dw,dr,de,invalidate,msip,mtip,meip,seip:std_logic;
  signal ia,id,da,wd,dd:word_t;signal ws:std_logic_vector(3 downto 0);
  signal v,w,r,e,clint_hit,plic_hit,clint_valid,plic_valid,eth_hit,eth_valid,eth_ready:std_logic;
  signal a,data,q,cq,pq,eq:word_t;signal strobe:std_logic_vector(3 downto 0);
  signal time_value:std_logic_vector(63 downto 0);
  signal ihint,dhint:word_t;
begin
  cpu:entity work.rv32_ooo_core generic map(PRIVILEGED_ENABLE=>true,MMU_ENABLE=>true)
    port map(clk,resetn,iv,ia,ir,id,ie,dv,dw,da,wd,ws,dr,dd,de,halted,fault_pc,fault_cause,
      retire_valid,retire_pc,retire_insn,open,open,open,instret,open,open,invalidate,msip,mtip,meip,seip,time_value,
      i_hint=>ihint,d_hint=>dhint);
  ic:entity work.rv32_cache port map(clk,resetn,invalidate,iv,'0',ia,x"00000000","0000",ir,id,ie,
    i_valid,open,i_addr,open,open,i_ready,i_rdata,i_error,open,open,req_hint=>ihint);
  dc:entity work.rv32_cache port map(clk,resetn,'0',dv,dw,da,wd,ws,dr,dd,de,
    v,w,a,data,strobe,r,q,e,open,open,req_hint=>dhint);
  clint_hit<='1' when a(31 downto 16)=x"0200" else '0';
  plic_hit<='1' when a(31 downto 26)="010000" else '0';
  eth_hit<='1' when a(31 downto 16)=x"1002" else '0';
  clint_valid<=v and clint_hit;plic_valid<=v and plic_hit;eth_valid<=v and eth_hit;
  timer:entity work.rv32_clint port map(clk,resetn,clint_valid,w,a,data,strobe,cq,msip,mtip,time_value);
  controller:entity work.rv32_plic port map(clk,resetn,plic_valid,w,a,data,strobe,pq,irq_sources,meip,seip);
  ethernet:entity work.rv32_eth_mac port map(clk,resetn,eth_valid,w,a,data,strobe,eth_ready,eq,eth_irq,
    mii_rx_clk,mii_rx_dv,mii_rxd,mii_tx_clk,mii_tx_en,mii_txd);
  d_valid<=v and not clint_hit and not plic_hit and not eth_hit;d_write<=w;d_addr<=a;d_wdata<=data;d_wstrb<=strobe;
  r<='1' when clint_hit='1' or plic_hit='1' else eth_ready when eth_hit='1' else d_ready;
  q<=cq when clint_hit='1' else pq when plic_hit='1' else eq when eth_hit='1' else d_rdata;
  e<='0' when clint_hit='1' or plic_hit='1' or eth_hit='1' else d_error;
end architecture;
