-- AXI4-Lite slave adapter for peripherals with a held native request.
-- One transaction at a time; a write needs both AW and W, reads wait behind it.
-- The native request stays valid with stable fields until req_ready.
library ieee;
use ieee.std_logic_1164.all;
entity rv32_axi_native is
  port(clk,resetn:in std_logic;
    s_axi_awaddr:in std_logic_vector(31 downto 0);s_axi_awvalid:in std_logic;s_axi_awready:out std_logic;
    s_axi_wdata:in std_logic_vector(31 downto 0);s_axi_wstrb:in std_logic_vector(3 downto 0);
    s_axi_wvalid:in std_logic;s_axi_wready:out std_logic;
    s_axi_bresp:out std_logic_vector(1 downto 0);s_axi_bvalid:out std_logic;s_axi_bready:in std_logic;
    s_axi_araddr:in std_logic_vector(31 downto 0);s_axi_arvalid:in std_logic;s_axi_arready:out std_logic;
    s_axi_rdata:out std_logic_vector(31 downto 0);s_axi_rresp:out std_logic_vector(1 downto 0);
    s_axi_rvalid:out std_logic;s_axi_rready:in std_logic;
    req_valid,req_write:out std_logic;req_addr,req_wdata:out std_logic_vector(31 downto 0);
    req_wstrb:out std_logic_vector(3 downto 0);req_ready:in std_logic;req_rdata:in std_logic_vector(31 downto 0));
end entity;
architecture rtl of rv32_axi_native is
  type state_t is (IDLE,WRITING,READING,WRITE_RESPONSE,READ_RESPONSE);
  signal state:state_t:=IDLE;
  signal aw_full,w_full,ar_full:std_logic:='0';
  signal aw,wd,ar,rd:std_logic_vector(31 downto 0):=(others=>'0');
  signal strobe:std_logic_vector(3 downto 0):=(others=>'0');
begin
  s_axi_awready<=resetn and not aw_full;
  s_axi_wready<=resetn and not w_full;
  s_axi_arready<=resetn and not ar_full;
  s_axi_bvalid<='1' when state=WRITE_RESPONSE else '0';s_axi_bresp<="00";
  s_axi_rvalid<='1' when state=READ_RESPONSE else '0';s_axi_rresp<="00";s_axi_rdata<=rd;
  req_valid<='1' when state=WRITING or state=READING else '0';
  req_write<='1' when state=WRITING else '0';
  req_addr<=aw when state=WRITING else ar;req_wdata<=wd;req_wstrb<=strobe;
  process(clk) begin
    if rising_edge(clk) then
      if resetn='0' then state<=IDLE;aw_full<='0';w_full<='0';ar_full<='0';
      else
        if s_axi_awvalid='1' and aw_full='0' then aw<=s_axi_awaddr;aw_full<='1';end if;
        if s_axi_wvalid='1' and w_full='0' then wd<=s_axi_wdata;strobe<=s_axi_wstrb;w_full<='1';end if;
        if s_axi_arvalid='1' and ar_full='0' then ar<=s_axi_araddr;ar_full<='1';end if;
        case state is
          when IDLE =>
            if aw_full='1' and w_full='1' then state<=WRITING;
            elsif ar_full='1' then state<=READING;end if;
          when WRITING => if req_ready='1' then state<=WRITE_RESPONSE;end if;
          when READING => if req_ready='1' then rd<=req_rdata;state<=READ_RESPONSE;end if;
          when WRITE_RESPONSE =>
            if s_axi_bready='1' then state<=IDLE;aw_full<='0';w_full<='0';end if;
          when READ_RESPONSE =>
            if s_axi_rready='1' then state<=IDLE;ar_full<='0';end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
