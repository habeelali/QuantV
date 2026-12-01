-- Simulation assembly matching the block design's original RTL: Linux-profile
-- CPU, both caches, arbiter and AXI4 bridge (burst fills, posted DDR writes), plus the CLINT/PLIC/Ethernet
-- AXI slaves (the MAC's MII pins and interrupt are exposed for a PHY model).
-- The vendor interconnect, UART16550 and PS DDR are outside this top; a harness
-- connects the exposed master to the slaves and models DDR/UART/boot memory.
library ieee;
use ieee.std_logic_1164.all;
use work.rv32_pkg.all;
entity rv32_axi_soc is
  port(clk,resetn:in std_logic;
    m_awaddr:out word_t;m_awvalid:out std_logic;m_awready:in std_logic;
    m_wdata:out word_t;m_wstrb:out std_logic_vector(3 downto 0);m_wvalid:out std_logic;m_wready:in std_logic;
    m_bresp:in std_logic_vector(1 downto 0);m_bvalid:in std_logic;m_bready:out std_logic;
    m_araddr:out word_t;m_arvalid:out std_logic;m_arready:in std_logic;
    m_rdata:in word_t;m_rresp:in std_logic_vector(1 downto 0);m_rvalid:in std_logic;m_rready:out std_logic;
    m_arlen:out std_logic_vector(7 downto 0);m_rlast:in std_logic;
    m_awlen:out std_logic_vector(7 downto 0);m_wlast:out std_logic;
    clint_awaddr:in word_t;clint_awvalid:in std_logic;clint_awready:out std_logic;
    clint_wdata:in word_t;clint_wstrb:in std_logic_vector(3 downto 0);clint_wvalid:in std_logic;clint_wready:out std_logic;
    clint_bresp:out std_logic_vector(1 downto 0);clint_bvalid:out std_logic;clint_bready:in std_logic;
    clint_araddr:in word_t;clint_arvalid:in std_logic;clint_arready:out std_logic;
    clint_rdata:out word_t;clint_rresp:out std_logic_vector(1 downto 0);clint_rvalid:out std_logic;clint_rready:in std_logic;
    plic_awaddr:in word_t;plic_awvalid:in std_logic;plic_awready:out std_logic;
    plic_wdata:in word_t;plic_wstrb:in std_logic_vector(3 downto 0);plic_wvalid:in std_logic;plic_wready:out std_logic;
    plic_bresp:out std_logic_vector(1 downto 0);plic_bvalid:out std_logic;plic_bready:in std_logic;
    plic_araddr:in word_t;plic_arvalid:in std_logic;plic_arready:out std_logic;
    plic_rdata:out word_t;plic_rresp:out std_logic_vector(1 downto 0);plic_rvalid:out std_logic;plic_rready:in std_logic;
    eth_awaddr:in word_t;eth_awvalid:in std_logic;eth_awready:out std_logic;
    eth_wdata:in word_t;eth_wstrb:in std_logic_vector(3 downto 0);eth_wvalid:in std_logic;eth_wready:out std_logic;
    eth_bresp:out std_logic_vector(1 downto 0);eth_bvalid:out std_logic;eth_bready:in std_logic;
    eth_araddr:in word_t;eth_arvalid:in std_logic;eth_arready:out std_logic;
    eth_rdata:out word_t;eth_rresp:out std_logic_vector(1 downto 0);eth_rvalid:out std_logic;eth_rready:in std_logic;
    eth_irq:out std_logic;
    mii_rx_clk,mii_rx_dv:in std_logic;mii_rxd:in std_logic_vector(3 downto 0);
    mii_tx_clk:in std_logic;mii_tx_en:out std_logic;mii_txd:out std_logic_vector(3 downto 0);
    irq_sources:in std_logic_vector(7 downto 0);
    halted:out std_logic;fault_pc,fault_cause:out word_t;
    retire_valid:out std_logic;retire_pc,retire_insn:out word_t;instret:out std_logic_vector(63 downto 0));
end entity;
architecture structural of rv32_axi_soc is
  signal iv,ir,ie,dv,dw,dr,de,invalidate,msip,mtip,meip,seip:std_logic;
  signal ia,id,da,wd,dd,ihint,dhint:word_t;signal ws:std_logic_vector(3 downto 0);
  signal liv,lir,lie,ldv,ldw,ldr,lde:std_logic;
  signal lia,lid,lda,ldwd,ldrd:word_t;signal ldws:std_logic_vector(3 downto 0);
  signal qv,qw,qr,qe:std_logic;signal qa,qwd,qrd:word_t;signal qs:std_logic_vector(3 downto 0);
  signal time_value:std_logic_vector(63 downto 0);
  signal ib,db,qb,ql,wce:std_logic;
begin
  -- Board configuration: TLB_BITS 3, 8 KiB caches with 32-byte lines, D-cache
  -- write combining, 8-beat bursts.
  cpu:entity work.rv32_ooo_core generic map(PRIVILEGED_ENABLE=>true,MMU_ENABLE=>true,TLB_BITS=>3)
    port map(clk,resetn,iv,ia,ir,id,ie,dv,dw,da,wd,ws,dr,dd,de,halted,fault_pc,fault_cause,
      retire_valid,retire_pc,retire_insn,open,open,open,instret,open,open,invalidate,msip,mtip,meip,seip,time_value,
      i_hint=>ihint,d_hint=>dhint,dstore_empty=>wce);
  ic:entity work.rv32_cache generic map(INDEX_BITS=>8,LINE_BITS=>3) port map(clk,resetn,invalidate,iv,'0',ia,x"00000000","0000",ir,id,ie,
    liv,open,lia,open,open,lir,lid,lie,open,open,req_hint=>ihint,mem_burst=>ib);
  dc:entity work.rv32_cache generic map(INDEX_BITS=>8,LINE_BITS=>3,WRITE_COMBINE=>true)
    port map(clk,resetn,'0',dv,dw,da,wd,ws,dr,dd,de,
    ldv,ldw,lda,ldwd,ldws,ldr,ldrd,lde,open,open,req_hint=>dhint,mem_burst=>db,wc_empty=>wce,flush_request=>liv);
  arbiter:entity work.rv32_mem_arbiter port map(clk,resetn,liv,lia,lir,lid,lie,ldv,ldw,lda,ldwd,ldws,ldr,ldrd,lde,
    qv,qw,qa,qwd,qs,qr,qrd,qe,i_burst=>ib,d_burst=>db,req_burst=>qb,req_last=>ql,fetch_allowed=>wce);
  bridge:entity work.rv32_axi_bridge generic map(BURST_LEN=>8) port map(clk,resetn,qv,qw,qa,qwd,qs,qr,qrd,qe,
    m_awaddr,open,m_awvalid,m_awready,m_wdata,m_wstrb,m_wvalid,m_wready,m_bresp,m_bvalid,m_bready,
    m_araddr,open,m_arvalid,m_arready,m_rdata,m_rresp,m_rvalid,m_rready,
    req_burst=>qb,req_last=>ql,m_axi_arlen=>m_arlen,m_axi_rlast=>m_rlast,m_axi_awlen=>m_awlen,m_axi_wlast=>m_wlast);
  timer:entity work.rv32_clint_axi port map(clk,resetn,clint_awaddr,"000",clint_awvalid,clint_awready,
    clint_wdata,clint_wstrb,clint_wvalid,clint_wready,clint_bresp,clint_bvalid,clint_bready,
    clint_araddr,"000",clint_arvalid,clint_arready,clint_rdata,clint_rresp,clint_rvalid,clint_rready,msip,mtip,time_value);
  controller:entity work.rv32_plic_axi port map(clk,resetn,plic_awaddr,"000",plic_awvalid,plic_awready,
    plic_wdata,plic_wstrb,plic_wvalid,plic_wready,plic_bresp,plic_bvalid,plic_bready,
    plic_araddr,"000",plic_arvalid,plic_arready,plic_rdata,plic_rresp,plic_rvalid,plic_rready,irq_sources,meip,seip);
  ethernet:entity work.rv32_eth_axi port map(clk,resetn,eth_awaddr,"000",eth_awvalid,eth_awready,
    eth_wdata,eth_wstrb,eth_wvalid,eth_wready,eth_bresp,eth_bvalid,eth_bready,
    eth_araddr,"000",eth_arvalid,eth_arready,eth_rdata,eth_rresp,eth_rvalid,eth_rready,eth_irq,
    mii_rx_clk,mii_rx_dv,mii_rxd,mii_tx_clk,mii_tx_en,mii_txd);
end architecture;
