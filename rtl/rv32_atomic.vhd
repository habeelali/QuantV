-- RV32A word engine. Single hart, no other runtime memory writer.
-- The owning MEM stage serializes data operations through the full RMW.
-- Any trap/context flush/ordinary store conservatively clears reservations.
-- An SC is accepted on the registered reservation alone; an invalidation in
-- its accept cycle is registered and checked in SC_CHECK, a cycle with no
-- memory request, so the SC fails before its store is raised. mem_valid
-- depends on the state register only (keeps it off the D$/stall paths).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_atomic is
  port(clk,resetn,invalidate:in std_logic;
    req_valid:in std_logic;operation:in std_logic_vector(4 downto 0);address,operand:in word_t;
    req_ready:out std_logic;result:out word_t;req_error:out std_logic;
    mem_valid,mem_write:out std_logic;mem_address,mem_wdata:out word_t;
    mem_ready:in std_logic;mem_rdata:in word_t;mem_error:in std_logic);
end entity;
architecture rtl of rv32_atomic is
  type state_t is(IDLE,READING,SC_CHECK,WRITING,RESPONSE);
  signal state:state_t:=IDLE;
  signal op:std_logic_vector(4 downto 0):=(others=>'0');
  signal addr,value,write_value,reservation_address:word_t:=(others=>'0');
  signal reservation,invalidated:std_logic:='0';
begin
  req_ready<='1' when state=RESPONSE else '0';
  mem_valid<='1' when state=READING or state=WRITING else '0';
  mem_write<='1' when state=WRITING else '0';mem_address<=addr;mem_wdata<=write_value;
  process(clk)
    variable w:word_t;
  begin
    if rising_edge(clk) then
      invalidated<=invalidate;
      if resetn='0' then
        state<=IDLE;reservation<='0';req_error<='0';result<=(others=>'0');
      else
        case state is
          when IDLE => if req_valid='1' then
            addr<=address;value<=operand;op<=operation;req_error<='0';
            if operation="00011" then
              reservation<='0';result<=x"00000001";
              if reservation='1' and reservation_address=address then
                state<=SC_CHECK;write_value<=operand;result<=(others=>'0');
              else state<=RESPONSE;end if;
            else
              if operation/="00010" then reservation<='0';end if;
              state<=READING;
            end if;
          end if;
          when READING => if mem_ready='1' then
            result<=mem_rdata;
            if mem_error='1' then req_error<='1';reservation<='0';state<=RESPONSE;
            elsif op="00010" then
              reservation<='1';reservation_address<=addr;state<=RESPONSE;
            else
              w:=mem_rdata;
              case op is
                when "00000" => w:=add(mem_rdata,value);
                when "00001" => w:=value;
                when "00100" => w:=mem_rdata xor value;
                when "01100" => w:=mem_rdata and value;
                when "01000" => w:=mem_rdata or value;
                when "10000" => if signed(value)<signed(mem_rdata) then w:=value;end if;
                when "10100" => if signed(value)>signed(mem_rdata) then w:=value;end if;
                when "11000" => if unsigned(value)<unsigned(mem_rdata) then w:=value;end if;
                when "11100" => if unsigned(value)>unsigned(mem_rdata) then w:=value;end if;
                when others => req_error<='1';state<=RESPONSE;
              end case;
              write_value<=w;
              if op="00000" or op="00001" or op="00100" or op="01100" or op="01000" or
                 op="10000" or op="10100" or op="11000" or op="11100" then state<=WRITING;end if;
            end if;
          end if;
          when SC_CHECK =>
            if invalidated='1' then result<=x"00000001";state<=RESPONSE;else state<=WRITING;end if;
          when WRITING => if mem_ready='1' then req_error<=mem_error;state<=RESPONSE;end if;
          when RESPONSE => state<=IDLE;
        end case;
        if invalidate='1' then reservation<='0';end if;
      end if;
    end if;
  end process;
end architecture;
