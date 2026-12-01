library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package rv32_pkg is
  subtype word_t is std_logic_vector(31 downto 0);
  type pmp_cfg_array_t is array(natural range <>) of std_logic_vector(7 downto 0);
  type pmp_addr_array_t is array(natural range <>) of word_t;
  function add(a,b : word_t) return word_t;
  function sext(a : std_logic_vector) return word_t;
  function idx(a : std_logic_vector(4 downto 0)) return natural;
  function flag(a : boolean) return std_logic;
end package;
package body rv32_pkg is
  function add(a,b : word_t) return word_t is
  begin return std_logic_vector(unsigned(a)+unsigned(b)); end;
  function sext(a : std_logic_vector) return word_t is
  begin return std_logic_vector(resize(signed(a),32)); end;
  function idx(a : std_logic_vector(4 downto 0)) return natural is
  begin return to_integer(unsigned(a)); end;
  function flag(a : boolean) return std_logic is
  begin if a then return '1'; else return '0'; end if; end;
end package body;
