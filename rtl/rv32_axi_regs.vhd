-- AXI4-Lite register endpoint. Independent one-entry AW/W/AR buffers.
-- Native register operations are single-cycle pulses; responses hold under stall.
library ieee;
use ieee.std_logic_1164.all;
entity rv32_axi_regs is
  port(clk,resetn:in std_logic;
    s_axi_awaddr:in std_logic_vector(31 downto 0);s_axi_awprot:in std_logic_vector(2 downto 0);
    s_axi_awvalid:in std_logic;s_axi_awready:out std_logic;
    s_axi_wdata:in std_logic_vector(31 downto 0);s_axi_wstrb:in std_logic_vector(3 downto 0);
    s_axi_wvalid:in std_logic;s_axi_wready:out std_logic;
    s_axi_bresp:out std_logic_vector(1 downto 0);s_axi_bvalid:out std_logic;s_axi_bready:in std_logic;
    s_axi_araddr:in std_logic_vector(31 downto 0);s_axi_arprot:in std_logic_vector(2 downto 0);
    s_axi_arvalid:in std_logic;s_axi_arready:out std_logic;
    s_axi_rdata:out std_logic_vector(31 downto 0);s_axi_rresp:out std_logic_vector(1 downto 0);
    s_axi_rvalid:out std_logic;s_axi_rready:in std_logic;
    reg_valid,reg_write:out std_logic;reg_addr,reg_wdata:out std_logic_vector(31 downto 0);
    reg_wstrb:out std_logic_vector(3 downto 0);reg_rdata:in std_logic_vector(31 downto 0));
end entity;
architecture rtl of rv32_axi_regs is
  signal aw_full,w_full,ar_full,b_valid,r_valid:std_logic:='0';
  signal aw,wd,ar,rd:std_logic_vector(31 downto 0):=(others=>'0');
  signal strobe:std_logic_vector(3 downto 0):=(others=>'0');
  signal br,rr:std_logic_vector(1 downto 0):="00";
  signal do_write,do_read:std_logic;
begin
  s_axi_awready<=resetn and not aw_full and not b_valid;
  s_axi_wready<=resetn and not w_full and not b_valid;
  s_axi_arready<=resetn and not ar_full and not r_valid;
  s_axi_bvalid<=b_valid;s_axi_bresp<=br;
  s_axi_rvalid<=r_valid;s_axi_rresp<=rr;s_axi_rdata<=rd;
  do_write<=resetn and aw_full and w_full and not b_valid;
  do_read<=resetn and ar_full and not r_valid and not do_write;
  reg_valid<=(do_write and not aw(1) and not aw(0)) or (do_read and not ar(1) and not ar(0));
  reg_write<=do_write;reg_addr<=aw when do_write='1' else ar;reg_wdata<=wd;reg_wstrb<=strobe;
  process(clk) begin
    if rising_edge(clk) then
      if resetn='0' then aw_full<='0';w_full<='0';ar_full<='0';b_valid<='0';r_valid<='0';rd<=(others=>'0');br<="00";rr<="00";
      else
        if s_axi_awvalid='1' and s_axi_awready='1' then aw<=s_axi_awaddr;aw_full<='1';end if;
        if s_axi_wvalid='1' and s_axi_wready='1' then wd<=s_axi_wdata;strobe<=s_axi_wstrb;w_full<='1';end if;
        if s_axi_arvalid='1' and s_axi_arready='1' then ar<=s_axi_araddr;ar_full<='1';end if;
        if b_valid='1' and s_axi_bready='1' then b_valid<='0';end if;
        if r_valid='1' and s_axi_rready='1' then r_valid<='0';end if;
        if do_write='1' then
          aw_full<='0';w_full<='0';b_valid<='1';br<="00";
          if aw(1 downto 0)/="00" then br<="10";end if;
        elsif do_read='1' then
          ar_full<='0';r_valid<='1';rr<="00";rd<=reg_rdata;
          if ar(1 downto 0)/="00" then rr<="10";rd<=(others=>'0');end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
