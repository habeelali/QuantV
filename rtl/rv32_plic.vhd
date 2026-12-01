-- Eight level-sensitive sources (input bit 0 is source ID 1), M/S contexts.
-- Three-bit priorities; lowest ID wins ties. Claim ignores threshold as specified.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_plic is
  port(clk,resetn,req_valid,req_write:in std_logic;req_addr,req_wdata:in word_t;
    req_wstrb:in std_logic_vector(3 downto 0);req_rdata:out word_t;
    irq_sources:in std_logic_vector(7 downto 0);irq_meip,irq_seip:out std_logic);
end entity;
architecture rtl of rv32_plic is
  type priorities_t is array(0 to 8) of unsigned(2 downto 0);
  type enables_t is array(0 to 1) of std_logic_vector(8 downto 0);
  type thresholds_t is array(0 to 1) of unsigned(2 downto 0);
  type ids_t is array(0 to 1) of natural range 0 to 8;
  signal priority:priorities_t:=(others=>(others=>'0'));
  signal enabled:enables_t:=(others=>(others=>'0'));
  signal threshold:thresholds_t:=(others=>(others=>'0'));
  signal pending,inflight:std_logic_vector(8 downto 0):=(others=>'0');
  signal sync1,sync2:std_logic_vector(7 downto 0):=(others=>'0');
  attribute ASYNC_REG:string;
  attribute ASYNC_REG of sync1,sync2:signal is "TRUE";
  signal best:ids_t:=(others=>0);signal notification:std_logic_vector(1 downto 0);
begin
  irq_meip<=notification(0);irq_seip<=notification(1);
  process(all)
    variable chosen:natural range 0 to 8;variable p:unsigned(2 downto 0);variable notify:boolean;
  begin
    for c in 0 to 1 loop
      chosen:=0;p:=(others=>'0');notify:=false;
      for id in 1 to 8 loop
        if pending(id)='1' and enabled(c)(id)='1' and priority(id)>p then chosen:=id;p:=priority(id);end if;
        -- Notification only needs an OR of eligible sources, not the serial
        -- winner/priority mux used by claim. Keep that mux off the CPU IRQ path.
        notify:=notify or (pending(id)='1' and enabled(c)(id)='1' and priority(id)>threshold(c));
      end loop;
      best(c)<=chosen;notification(c)<=flag(notify);
    end loop;
  end process;
  process(all)
    variable n:natural;
  begin
    n:=to_integer(unsigned(req_addr(25 downto 0)));req_rdata<=(others=>'0');
    if n>=4 and n<=32 and n mod 4=0 then req_rdata(2 downto 0)<=std_logic_vector(priority(n/4));
    else
      case n is
        when 16#1000# => req_rdata(8 downto 0)<=pending;
        when 16#2000# => req_rdata(8 downto 0)<=enabled(0);
        when 16#2080# => req_rdata(8 downto 0)<=enabled(1);
        when 16#200000# => req_rdata(2 downto 0)<=std_logic_vector(threshold(0));
        when 16#201000# => req_rdata(2 downto 0)<=std_logic_vector(threshold(1));
        when 16#200004# => req_rdata<=std_logic_vector(to_unsigned(best(0),32));
        when 16#201004# => req_rdata<=std_logic_vector(to_unsigned(best(1),32));
        when others => null;
      end case;
    end if;
  end process;
  process(clk)
    variable n,c,id:natural;variable mask:word_t;
  begin
    if rising_edge(clk) then
      if resetn='0' then
        priority<=(others=>(others=>'0'));enabled<=(others=>(others=>'0'));threshold<=(others=>(others=>'0'));
        pending<=(others=>'0');inflight<=(others=>'0');sync1<=(others=>'0');sync2<=(others=>'0');
      else
        sync1<=irq_sources;sync2<=sync1;
        for k in 1 to 8 loop
          if sync2(k-1)='1' and pending(k)='0' and inflight(k)='0' then pending(k)<='1';end if;
        end loop;
        if req_valid='1' then
          n:=to_integer(unsigned(req_addr(25 downto 0)));
          if n=16#200004# or n=16#201004# then
            if n=16#200004# then c:=0;else c:=1;end if;
            if req_write='0' then
              id:=best(c);if id/=0 then pending(id)<='0';inflight(id)<='1';end if;
            elsif req_wstrb="1111" and unsigned(req_wdata)>=1 and unsigned(req_wdata)<=8 then
              id:=to_integer(unsigned(req_wdata));
              if enabled(c)(id)='1' then inflight(id)<='0';end if;
            end if;
          elsif req_write='1' then
            if n>=4 and n<=32 and n mod 4=0 then
              if req_wstrb(0)='1' then priority(n/4)<=unsigned(req_wdata(2 downto 0));end if;
            elsif n=16#2000# or n=16#2080# then
              if n=16#2000# then c:=0;else c:=1;end if;
              mask:=(others=>'0');mask(8 downto 0):=enabled(c);
              for b in 0 to 3 loop
                if req_wstrb(b)='1' then mask(8*b+7 downto 8*b):=req_wdata(8*b+7 downto 8*b);end if;
              end loop;
              enabled(c)<=mask(8 downto 1)&'0';
            elsif n=16#200000# or n=16#201000# then
              if n=16#200000# then c:=0;else c:=1;end if;
              if req_wstrb(0)='1' then threshold(c)<=unsigned(req_wdata(2 downto 0));end if;
            end if;
          end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
