-- Two native masters sharing the D-cache port. Lock 0 spans complete AMOs;
-- lock 1 spans complete PTE walks, including A/D read/modify/write updates.
library ieee;
use ieee.std_logic_1164.all;
use work.rv32_pkg.all;
entity rv32_mem_mux2 is
  port(clk,resetn:in std_logic;
    lock0,v0,w0:in std_logic;a0,d0:in word_t;s0:in std_logic_vector(3 downto 0);
    r0:out std_logic;q0:out word_t;e0:out std_logic;
    lock1,v1,w1:in std_logic;a1,d1:in word_t;s1:in std_logic_vector(3 downto 0);
    r1:out std_logic;q1:out word_t;e1:out std_logic;
    valid,writing:out std_logic;address,data:out word_t;strobe:out std_logic_vector(3 downto 0);
    ready:in std_logic;read_data:in word_t;error:in std_logic);
end entity;
architecture rtl of rv32_mem_mux2 is
  type owner_t is(IDLE,CPU,WALKER);
  signal owner:owner_t:=IDLE;signal selected:std_logic;
begin
  selected<='1' when owner=WALKER else '0' when owner=CPU else
    '0' when lock0='1' else '1' when lock1='1' or (v1='1' and v0='0') else '0';
  valid<=v0 when selected='0' else v1;writing<=w0 when selected='0' else w1;
  address<=a0 when selected='0' else a1;data<=d0 when selected='0' else d1;strobe<=s0 when selected='0' else s1;
  r0<=ready and v0 and not selected;r1<=ready and v1 and selected;
  q0<=read_data;q1<=read_data;e0<=error;e1<=error;
  process(clk) begin
    if rising_edge(clk) then
      if resetn='0' then owner<=IDLE;
      else
        case owner is
          when IDLE =>
            if selected='0' and (lock0='1' or v0='1') then owner<=CPU;
            elsif selected='1' and (lock1='1' or v1='1') then owner<=WALKER;end if;
          when CPU => if lock0='0' and (v0='0' or ready='1') then owner<=IDLE;end if;
          when WALKER => if lock1='0' and (v1='0' or ready='1') then owner<=IDLE;end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
