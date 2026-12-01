library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;

entity rv32_alu is
  port(a,b : in word_t; op : in std_logic_vector(2 downto 0);
       sub_arith : in std_logic; y : out word_t);
end entity;
architecture rtl of rv32_alu is
begin
  process(all)
    variable v : word_t;
    variable shift : natural range 0 to 31;
  begin
    shift := to_integer(unsigned(b(4 downto 0))); v := (others=>'0');
    case op is
      when "000" =>
        if sub_arith='1' then v:=std_logic_vector(unsigned(a)-unsigned(b));
        else v:=add(a,b); end if;
      when "001" => v:=std_logic_vector(shift_left(unsigned(a),shift));
      when "010" => v(0):=flag(signed(a)<signed(b));
      when "011" => v(0):=flag(unsigned(a)<unsigned(b));
      when "100" => v:=a xor b;
      when "101" =>
        if sub_arith='1' then v:=std_logic_vector(shift_right(signed(a),shift));
        else v:=std_logic_vector(shift_right(unsigned(a),shift)); end if;
      when "110" => v:=a or b;
      when "111" => v:=a and b;
      when others => null;
    end case;
    y<=v;
  end process;
end architecture;
