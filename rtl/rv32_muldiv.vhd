-- RV32M unit. One held request, one completion.
-- Multiplication: both operands are extended to 33-bit signed values (sign or
-- zero per MUL/MULH/MULHSU/MULHU) and multiplied in one cycle on the DSP48
-- slices from registered operands: request, multiply, response (3 cycles).
-- Division: restoring radix-2 with no combinational divider; the dividend's
-- leading zero bits are skipped up front, so small dividends finish early.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_muldiv is
  port(clk,resetn,req_valid:in std_logic;op:in std_logic_vector(2 downto 0);
    a,b:in word_t;req_ready:out std_logic;result:out word_t);
end entity;
architecture rtl of rv32_muldiv is
  type state_t is(IDLE,MULTIPLY,DIVIDE,RESPONSE);
  signal state:state_t:=IDLE;
  signal operation:std_logic_vector(2 downto 0):="000";
  signal count:natural range 0 to 31:=0;
  signal factor_a,factor_b:signed(32 downto 0):=(others=>'0');
  signal quotient:unsigned(31 downto 0):=(others=>'0');
  signal remainder_reg,divisor:unsigned(32 downto 0):=(others=>'0');
  signal negative_quotient,negative_remainder:std_logic:='0';
  attribute use_dsp:string;
  attribute use_dsp of factor_a,factor_b:signal is "yes";
  function leading_zeros(v:unsigned(31 downto 0)) return natural is
  begin
    for i in 31 downto 0 loop
      if v(i)='1' then return 31-i;end if;
    end loop;
    return 31;
  end;
begin
  req_ready<='1' when state=RESPONSE else '0';
  process(clk)
    variable aa,bb,q:unsigned(31 downto 0);
    variable sa,sb:std_logic;
    variable product:signed(65 downto 0);
    variable r:unsigned(32 downto 0);
    variable skip:natural range 0 to 31;
  begin
    if rising_edge(clk) then
      if resetn='0' then state<=IDLE;result<=(others=>'0');
      else
        case state is
          when IDLE => if req_valid='1' then
            operation<=op;
            if op(2)='0' then
              -- MUL/MULHU: zero-extended; MULH: both signed; MULHSU: a signed.
              if op="001" or op="010" then factor_a<=signed(a(31)&a);else factor_a<=signed('0'&a);end if;
              if op="001" then factor_b<=signed(b(31)&b);else factor_b<=signed('0'&b);end if;
              state<=MULTIPLY;
            else
              aa:=unsigned(a);bb:=unsigned(b);sa:='0';sb:='0';
              if op(0)='0' then sa:=a(31);sb:=b(31);end if;
              if sa='1' then aa:=0-aa;end if;
              if sb='1' then bb:=0-bb;end if;
              negative_quotient<=sa xor sb;negative_remainder<=sa;
              if unsigned(b)=0 then
                if op(1)='1' then result<=a;else result<=x"ffffffff";end if;state<=RESPONSE;
              else
                -- Leading zeros of the dividend only shift zeros into the
                -- remainder: start that many steps in.
                skip:=leading_zeros(aa);
                quotient<=shift_left(aa,skip);count<=skip;
                divisor<=resize(bb,33);remainder_reg<=(others=>'0');state<=DIVIDE;
              end if;
            end if;
          end if;
          when MULTIPLY =>
            product:=factor_a*factor_b;
            if operation="000" then result<=std_logic_vector(product(31 downto 0));
            else result<=std_logic_vector(product(63 downto 32));end if;
            state<=RESPONSE;
          when DIVIDE =>
            r:=shift_left(remainder_reg,1);r(0):=quotient(31);q:=shift_left(quotient,1);
            if r>=divisor then r:=r-divisor;q(0):='1';end if;
            quotient<=q;remainder_reg<=r;
            if count=31 then
              if operation(1)='1' then
                if negative_remainder='1' then q:=0-r(31 downto 0);else q:=r(31 downto 0);end if;
              elsif negative_quotient='1' then q:=0-q;end if;
              result<=std_logic_vector(q);state<=RESPONSE;
            else count<=count+1;end if;
          when RESPONSE => state<=IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
