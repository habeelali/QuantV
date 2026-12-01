-- Runs the actual generated IP Integrator wrapper and AMD interconnect/BRAM IP.
-- scripts/sim_bd.tcl supplies PS fabric clock/reset only. No DDR/ARM simulation
-- or hardware operation is implied by this local boot-memory smoke test.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
entity tb_bd_boot is generic(CHECK_BARE:boolean:=true);end entity;
architecture test of tb_bd_boot is
  signal ps_clk:std_logic:='0';signal ps_reset:std_logic:='0';
  signal mii_clk:std_logic:='0';
  signal halt,serial:std_logic;
begin
  ps_clk<=not ps_clk after 15 ns;
  mii_clk<=not mii_clk after 20 ns; -- idle 25 MHz PHY clocks, no receive traffic
  ps_reset<='1' after 150 ns;
  dut:entity work.riscv_soc_wrapper port map(
    DDR_0_addr=>open,DDR_0_ba=>open,DDR_0_cas_n=>open,DDR_0_ck_n=>open,
    DDR_0_ck_p=>open,DDR_0_cke=>open,DDR_0_cs_n=>open,DDR_0_dm=>open,
    DDR_0_dq=>open,DDR_0_dqs_n=>open,DDR_0_dqs_p=>open,DDR_0_odt=>open,
    DDR_0_ras_n=>open,DDR_0_reset_n=>open,DDR_0_we_n=>open,
    FIXED_IO_0_ddr_vrn=>open,FIXED_IO_0_ddr_vrp=>open,FIXED_IO_0_mio=>open,
    FIXED_IO_0_ps_clk=>ps_clk,FIXED_IO_0_ps_porb=>ps_reset,FIXED_IO_0_ps_srstb=>ps_reset,
    halted_0=>halt,sin_0=>'1',sout_0=>serial,
    mii_rx_clk_0=>mii_clk,mii_tx_clk_0=>mii_clk,mii_rx_dv_0=>'0',mii_rxd_0=>"0000",mii_tx_en_0=>open,mii_txd_0=>open);
  process begin
    wait for 50 us;
    if CHECK_BARE then
    assert halt='1' report "BD boot did not halt" severity failure;
    -- Tcl checks the internal fault PC/cause (EBREAK at 0x1000c, cause 3).
    report "BD_BOOT_PASS actual generated interconnect + initialized BRAM + VHDL core";
    end if;
    -- Tcl additionally checks instret and register data, then closes simulation.
    wait;
  end process;
end architecture;

entity tb_bd_interrupts is end;
architecture test of tb_bd_interrupts is begin
  fixture:entity work.tb_bd_boot generic map(CHECK_BARE=>false);
end architecture;
