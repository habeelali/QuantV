-- Tagged BTB with two-bit conditional direction counters.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_predictor is
  generic(ENABLE:boolean:=true;INDEX_BITS:positive:=6);
  port(clk,resetn,invalidate:in std_logic;
    lookup_pc:in word_t;predicted_taken:out std_logic;predicted_target:out word_t;
    train_valid:in std_logic;train_pc,train_target:in word_t;
    train_taken,train_conditional:in std_logic);
end entity;
architecture rtl of rv32_predictor is
  constant ENTRIES:positive:=2**INDEX_BITS;
  type words_t is array(0 to ENTRIES-1) of word_t;
  type counters_t is array(0 to ENTRIES-1) of unsigned(1 downto 0);
  signal tags,targets:words_t:=(others=>(others=>'0'));
  signal counters:counters_t:=(others=>"01");
  signal valid,conditional:std_logic_vector(0 to ENTRIES-1):=(others=>'0');
begin
  assert INDEX_BITS<=12 report "BTB index too large" severity failure;
  process(all)
    variable n:natural;
  begin
    n:=to_integer(unsigned(lookup_pc(INDEX_BITS+1 downto 2)));
    predicted_taken<='0';predicted_target<=add(lookup_pc,x"00000004");
    if ENABLE and valid(n)='1' and tags(n)=lookup_pc then
      if conditional(n)='0' or counters(n)(1)='1' then
        predicted_taken<='1';predicted_target<=targets(n);
      end if;
    end if;
  end process;
  process(clk)
    variable n:natural;
  begin
    if rising_edge(clk) then
      if resetn='0' or invalidate='1' then
        valid<=(others=>'0');conditional<=(others=>'0');counters<=(others=>"01");
      elsif ENABLE and train_valid='1' then
        n:=to_integer(unsigned(train_pc(INDEX_BITS+1 downto 2)));
        tags(n)<=train_pc;targets(n)<=train_target;valid(n)<='1';conditional(n)<=train_conditional;
        if valid(n)='0' or tags(n)/=train_pc or conditional(n)/=train_conditional then
          if train_taken='1' then counters(n)<="10";else counters(n)<="01";end if;
        elsif train_taken='1' then
          if counters(n)/="11" then counters(n)<=counters(n)+1;end if;
        else
          if counters(n)/="00" then counters(n)<=counters(n)-1;end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
