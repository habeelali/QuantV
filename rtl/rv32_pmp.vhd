-- Priority PMP comparator for the RV32 34-bit physical address space.
-- Lowest matching entry governs the entire access; partial matches fail.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_pmp is
  generic(ENTRIES:positive:=8);
  port(address:in std_logic_vector(33 downto 0);size:in std_logic_vector(2 downto 0);
    access_kind:in std_logic_vector(1 downto 0); -- 00 execute, 01 read, 10 write, 11 R+W
    privilege:in std_logic_vector(1 downto 0);
    cfg:in pmp_cfg_array_t(0 to ENTRIES-1);pmpaddr:in pmp_addr_array_t(0 to ENTRIES-1);
    allowed:out std_logic);
end entity;
architecture rtl of rv32_pmp is
begin
  process(all)
    variable first,last,low,high,base:unsigned(34 downto 0);
    variable mask:unsigned(33 downto 0);variable encoded:unsigned(31 downto 0);
    variable found,permission,ok:boolean;
  begin
    first:=resize(unsigned(address),35);
    last:=first+shift_left(to_unsigned(1,35),to_integer(unsigned(size)))-1;
    found:=false;ok:=privilege="11";
    if last(34)='1' then ok:=false;found:=true;end if;
    for k in 0 to ENTRIES-1 loop
      low:=(others=>'0');high:=(others=>'0');base:=shift_left(resize(unsigned(pmpaddr(k)),35),2);
      case cfg(k)(4 downto 3) is
        when "01" =>
          if k>0 then low:=shift_left(resize(unsigned(pmpaddr(k-1)),35),2);end if;
          high:=base;
        when "10" => low:=base;high:=base+4;
        when "11" =>
          -- x XOR (x+1) marks the encoded trailing-one run plus its boundary.
          -- Extending that mask by two byte bits avoids a variable barrel
          -- shift and a 32-step priority encoder for every comparator entry.
          encoded:=unsigned(pmpaddr(k));
          mask:=(encoded xor (encoded+1))&"11";
          low:=base and not resize(mask,35);
          high:=(low or resize(mask,35))+1;
        when others => null;
      end case;
      if not found and high>low and first<high and last>=low then
        found:=true;permission:=false;
        case access_kind is
          when "00" => permission:=cfg(k)(2)='1';
          when "01" => permission:=cfg(k)(0)='1';
          when "10" => permission:=cfg(k)(1)='1';
          when "11" => permission:=cfg(k)(0)='1' and cfg(k)(1)='1';
          when others => null;
        end case;
        if privilege="11" and cfg(k)(7)='0' then permission:=true;end if;
        ok:=permission and first>=low and last<high;
      end if;
    end loop;
    allowed<=flag(ok);
  end process;
end architecture;

-- Shared NAPOT masks for the word-granular checkers below, in 4-byte units:
-- pmpaddr XOR (pmpaddr+1) marks the encoded trailing-one run plus its
-- boundary bit. NA4 is an empty mask; TOR entries do not use a mask.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_pmp_masks is
  generic(ENTRIES:positive:=8);
  port(cfg:in pmp_cfg_array_t(0 to ENTRIES-1);pmpaddr:in pmp_addr_array_t(0 to ENTRIES-1);
    masks:out pmp_addr_array_t(0 to ENTRIES-1));
end entity;
architecture rtl of rv32_pmp_masks is
begin
  process(all) begin
    for k in 0 to ENTRIES-1 loop
      if cfg(k)(3)='1' then masks(k)<=pmpaddr(k) xor std_logic_vector(unsigned(pmpaddr(k))+1);
      else masks(k)<=(others=>'0');end if;
    end loop;
  end process;
end architecture;

-- Word-granular PMP check, equivalent to rv32_pmp for naturally aligned
-- accesses of at most 4 bytes (all the MMU presents). Such an access lies in
-- one 4-byte granule and every PMP boundary is a granule boundary, so a region
-- either contains it or misses it. One "below pmpaddr(k)" comparator per
-- entry serves as the TOR upper bound of entry k and lower bound of k+1.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_pmp_word is
  generic(ENTRIES:positive:=8);
  port(address:in std_logic_vector(33 downto 0);
    access_kind:in std_logic_vector(1 downto 0); -- 00 execute, 01 read, 10 write, 11 R+W
    privilege:in std_logic_vector(1 downto 0);
    cfg:in pmp_cfg_array_t(0 to ENTRIES-1);pmpaddr,masks:in pmp_addr_array_t(0 to ENTRIES-1);
    allowed:out std_logic);
end entity;
architecture rtl of rv32_pmp_word is
  signal below:std_logic_vector(ENTRIES-1 downto 0);
begin
  comparators:for k in 0 to ENTRIES-1 generate
    below(k)<=flag(unsigned(address(33 downto 2))<unsigned(pmpaddr(k)));
  end generate;
  process(all)
    variable found,hit,permission,ok:boolean;
  begin
    found:=false;ok:=privilege="11";
    for k in 0 to ENTRIES-1 loop
      case cfg(k)(4 downto 3) is
        when "01" =>
          hit:=below(k)='1';
          if k>0 then hit:=hit and below(k-1)='0';end if;
        when "10" | "11" => hit:=((address(33 downto 2) xor pmpaddr(k)) and not masks(k))=x"00000000";
        when others => hit:=false;
      end case;
      if not found and hit then
        found:=true;permission:=false;
        case access_kind is
          when "00" => permission:=cfg(k)(2)='1';
          when "01" => permission:=cfg(k)(0)='1';
          when "10" => permission:=cfg(k)(1)='1';
          when "11" => permission:=cfg(k)(0)='1' and cfg(k)(1)='1';
          when others => null;
        end case;
        if privilege="11" and cfg(k)(7)='0' then permission:=true;end if;
        ok:=permission;
      end if;
    end loop;
    allowed<=flag(ok);
  end process;
end architecture;
