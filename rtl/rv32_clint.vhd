-- Single-hart legacy CLINT map. CLK_HZ/TIME_HZ must be integral.
-- RV32 software uses high/low/high reads and the standard safe mtimecmp sequence.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_clint is
  generic(CLK_HZ:positive:=50000000;TIME_HZ:positive:=1000000);
  port(clk,resetn,req_valid,req_write:in std_logic;req_addr,req_wdata:in word_t;
    req_wstrb:in std_logic_vector(3 downto 0);req_rdata:out word_t;
    irq_msip,irq_mtip:out std_logic;time_value:out std_logic_vector(63 downto 0));
end entity;
architecture rtl of rv32_clint is
  constant DIVISOR:positive:=CLK_HZ/TIME_HZ;
  signal divider:natural range 0 to DIVISOR-1:=0;
  signal timer:unsigned(63 downto 0):=(others=>'0');
  signal compare:std_logic_vector(63 downto 0):=(others=>'1');
  signal msip:std_logic:='0';
begin
  assert CLK_HZ mod TIME_HZ=0 report "CLINT timebase must divide clock" severity failure;
  time_value<=std_logic_vector(timer);irq_msip<=msip;
  irq_mtip<='1' when timer>=unsigned(compare) else '0';
  process(all) begin
    req_rdata<=(others=>'0');
    case req_addr(15 downto 0) is
      when x"0000" => req_rdata(0)<=msip;
      when x"4000" => req_rdata<=compare(31 downto 0);
      when x"4004" => req_rdata<=compare(63 downto 32);
      when x"bff8" => req_rdata<=std_logic_vector(timer(31 downto 0));
      when x"bffc" => req_rdata<=std_logic_vector(timer(63 downto 32));
      when others => null;
    end case;
  end process;
  process(clk)
    variable next_timer:std_logic_vector(63 downto 0);
  begin
    if rising_edge(clk) then
      if resetn='0' then timer<=(others=>'0');compare<=(others=>'1');msip<='0';divider<=0;
      else
        next_timer:=std_logic_vector(timer);
        if divider=DIVISOR-1 then next_timer:=std_logic_vector(timer+1);divider<=0;
        else divider<=divider+1;end if;
        if req_valid='1' and req_write='1' then
          for b in 0 to 3 loop
            if req_wstrb(b)='1' then
              case req_addr(15 downto 0) is
                when x"0000" => if b=0 then msip<=req_wdata(0);end if;
                when x"4000" => compare(8*b+7 downto 8*b)<=req_wdata(8*b+7 downto 8*b);
                when x"4004" => compare(32+8*b+7 downto 32+8*b)<=req_wdata(8*b+7 downto 8*b);
                when x"bff8" => next_timer(8*b+7 downto 8*b):=req_wdata(8*b+7 downto 8*b);
                when x"bffc" => next_timer(32+8*b+7 downto 32+8*b):=req_wdata(8*b+7 downto 8*b);
                when others => null;
              end case;
            end if;
          end loop;
        end if;
        timer<=unsigned(next_timer);
      end if;
    end if;
  end process;
end architecture;
