-- Two-requester lock arbiter (data first). A granted requester keeps
-- the lower port until its request completes with req_last, so a burst line
-- fill (i_burst/d_burst, one completion per beat) is never split.
-- fetch_allowed='0' keeps new instruction requests off the port while the
-- data cache still buffers combined writes, which fetch must see.
library ieee;
use ieee.std_logic_1164.all;
entity rv32_mem_arbiter is
  port(clk,resetn : in std_logic;
    i_valid : in std_logic; i_addr : in std_logic_vector(31 downto 0);
    i_ready : out std_logic; i_rdata : out std_logic_vector(31 downto 0);i_error : out std_logic;
    d_valid,d_write : in std_logic;d_addr,d_wdata : in std_logic_vector(31 downto 0);d_wstrb : in std_logic_vector(3 downto 0);
    d_ready : out std_logic;d_rdata : out std_logic_vector(31 downto 0);d_error : out std_logic;
    req_valid,req_write : out std_logic;req_addr,req_wdata : out std_logic_vector(31 downto 0);req_wstrb : out std_logic_vector(3 downto 0);
    req_ready : in std_logic;req_rdata : in std_logic_vector(31 downto 0);req_error : in std_logic;
    i_burst,d_burst : in std_logic:='0';req_burst : out std_logic;req_last : in std_logic:='1';
    fetch_allowed : in std_logic:='1');
end entity;
architecture rtl of rv32_mem_arbiter is
  signal locked,owner,selected : std_logic := '0';
begin
  selected<=owner when locked='1' else d_valid;
  req_valid<=d_valid when selected='1' else i_valid and (locked or fetch_allowed); -- never cut a granted fill
  req_burst<=d_burst when selected='1' else i_burst;
  req_write<=selected and d_write;req_addr<=d_addr when selected='1' else i_addr;
  req_wdata<=d_wdata;req_wstrb<=d_wstrb when selected='1' else "0000";
  i_ready<=req_ready and not selected;d_ready<=req_ready and selected;
  i_rdata<=req_rdata;d_rdata<=req_rdata;i_error<=req_error;d_error<=req_error;
  process(clk) begin
    if rising_edge(clk) then
      if resetn='0' then locked<='0';owner<='0';
      elsif req_valid='1' then
        if req_ready='1' and req_last='1' then locked<='0';else locked<='1';owner<=selected;end if;
      end if;
    end if;
  end process;
end architecture;
