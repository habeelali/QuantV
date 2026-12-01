-- Privileged CSR/trap state engine. Integration is a separate step:
-- csr_commit/trap_valid/returns must be asserted once, at an architectural
-- boundary, after older memory effects drain. No PMP is implemented here yet.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_csr is
  generic(ENABLE_M:boolean:=true;ENABLE_A:boolean:=false;SV32_SUPPORTED:boolean:=false;
    PMP_ENTRIES:positive:=8);
  port(clk,resetn:in std_logic;
    csr_valid,csr_commit,csr_write:in std_logic;
    csr_address:in std_logic_vector(11 downto 0);
    csr_op:in std_logic_vector(1 downto 0);csr_source:in word_t;
    csr_read:out word_t;csr_illegal:out std_logic;
    trap_valid,trap_interrupt:in std_logic;trap_cause,trap_pc,trap_tval:in word_t;
    mret,sret:in std_logic;return_illegal:out std_logic;
    redirect_valid:out std_logic;redirect_pc:out word_t;
    retired:in std_logic;time_value:in std_logic_vector(63 downto 0);
    events:in std_logic_vector(3 downto 0);
    msip,mtip,meip,seip:in std_logic;
    irq_pending,wake_pending:out std_logic;irq_cause:out word_t;
    privilege:out std_logic_vector(1 downto 0);
    status_out,satp_out:out word_t;
    pmpcfg:out pmp_cfg_array_t(0 to PMP_ENTRIES-1):=(others=>(others=>'0'));
    pmpaddr:out pmp_addr_array_t(0 to PMP_ENTRIES-1):=(others=>(others=>'0')));
end entity;
architecture rtl of rv32_csr is
  constant MSTATUS_MASK:word_t:=x"007e19aa";
  constant SSTATUS_MASK:word_t:=x"000c0122";
  constant INTERRUPT_MASK:word_t:=x"00000aaa";
  constant DELEG_INTERRUPT_MASK:word_t:=x"00000222";
  constant EXCEPTION_MASK:word_t:=x"0000b3ff";
  signal mode:std_logic_vector(1 downto 0):="11";
  signal status,medeleg,mideleg,mie,sw_pending,mip:word_t:=(others=>'0');
  signal mtvec,stvec,mepc,sepc,mcause,scause,mtval,stval,mscratch,sscratch,satp:word_t:=(others=>'0');
  signal mcounteren,scounteren,inhibit:word_t:=(others=>'0');
  signal cycle_counter,inst_counter:unsigned(63 downto 0):=(others=>'0');
  type counters_t is array(0 to 3) of unsigned(63 downto 0);
  type selectors_t is array(0 to 3) of natural range 0 to 4;
  signal hpm:counters_t:=(others=>(others=>'0'));
  signal selectors:selectors_t:=(others=>0);
  signal read_value,write_value:word_t;
  signal bad,to_supervisor,bad_return:std_logic;
  signal pmp_config:pmp_cfg_array_t(0 to PMP_ENTRIES-1):=(others=>(others=>'0'));
  signal pmp_address:pmp_addr_array_t(0 to PMP_ENTRIES-1):=(others=>(others=>'0'));
  type priorities_t is array(0 to 5) of natural;
  constant PRIORITY:priorities_t:=(11,3,7,9,1,5);
  function vector_warl(value:word_t) return word_t is
    variable v:word_t:=value;
  begin if value(1 downto 0)/="01" then v(1 downto 0):="00";end if;return v;end;
begin
  assert PMP_ENTRIES<=64 report "RV32 supports at most 64 PMP entries" severity failure;
  pmpcfg<=pmp_config;pmpaddr<=pmp_address;
  privilege<=mode;status_out<=status;satp_out<=satp;csr_read<=read_value;csr_illegal<=bad;
  bad_return<=flag((mret='1' and mode/="11") or (sret='1' and
    (mode="00" or (mode="01" and status(22)='1'))));
  return_illegal<=bad_return;
  process(all)
    variable v:word_t;
  begin
    v:=sw_pending and DELEG_INTERRUPT_MASK;
    v(3):=msip;v(7):=mtip;v(11):=meip;v(9):=sw_pending(9) or seip;mip<=v;
  end process;
  process(all)
    variable found,eligible:boolean;variable n:natural;
  begin
    irq_pending<='0';irq_cause<=(others=>'0');wake_pending<=flag((mie and mip)/=x"00000000");found:=false;
    for k in PRIORITY'range loop
      n:=PRIORITY(k);eligible:=false;
      if mie(n)='1' and mip(n)='1' then
        if mideleg(n)='0' then eligible:=mode/="11" or status(3)='1';
        else eligible:=mode="00" or (mode="01" and status(1)='1');end if;
      end if;
      if eligible and not found then
        irq_pending<='1';irq_cause<=x"80000000" or std_logic_vector(to_unsigned(n,32));found:=true;
      end if;
    end loop;
  end process;
  process(all)
    variable n:natural;variable vec,pc:word_t;variable delegate:std_logic;
  begin
    n:=to_integer(unsigned(trap_cause(4 downto 0)));delegate:='0';
    if mode/="11" and unsigned(trap_cause(30 downto 0))<32 then
      if trap_interrupt='1' then delegate:=mideleg(n);else delegate:=medeleg(n);end if;
    end if;
    to_supervisor<=delegate;
    if delegate='1' then vec:=stvec;else vec:=mtvec;end if;
    pc:=vec and x"fffffffc";
    if trap_interrupt='1' and vec(1 downto 0)="01" then pc:=add(pc,std_logic_vector(shift_left(unsigned(trap_cause),2)));end if;
    redirect_valid<=trap_valid or ((mret or sret) and not bad_return);
    if trap_valid='1' then redirect_pc<=pc;
    elsif mret='1' then redirect_pc<=mepc;else redirect_pc<=sepc;end if;
  end process;
  process(all)
    variable v,base,w:word_t;variable legal:boolean;variable number,ci:natural;
  begin
    number:=to_integer(unsigned(csr_address));v:=(others=>'0');legal:=true;
    case number is
      when 16#100# => v:=status and SSTATUS_MASK;
      when 16#104# => v:=mie and mideleg;
      when 16#105# => v:=stvec;
      when 16#106# => v:=scounteren;
      when 16#10a# => null; -- senvcfg: implemented fields fixed zero
      when 16#140# => v:=sscratch;
      when 16#141# => v:=sepc;
      when 16#142# => v:=scause;
      when 16#143# => v:=stval;
      when 16#144# => v:=mip and mideleg;
      when 16#180# => v:=satp;if mode="01" and status(20)='1' then legal:=false;end if;
      when 16#300# => v:=status;
      when 16#301# => v:=x"40140100";v(12):=flag(ENABLE_M);v(0):=flag(ENABLE_A);
      when 16#302# => v:=medeleg;
      when 16#303# => v:=mideleg;
      when 16#304# => v:=mie;
      when 16#305# => v:=mtvec;
      when 16#306# => v:=mcounteren;
      when 16#30a# | 16#31a# | 16#310# => null; -- environment/status high halves: fixed zero
      when 16#320# => v:=inhibit;
      when 16#323# to 16#326# => v:=std_logic_vector(to_unsigned(selectors(number-16#323#),32));
      when 16#327# to 16#33f# => null; -- unimplemented event counters are WARL zero
      when 16#340# => v:=mscratch;
      when 16#341# => v:=mepc;
      when 16#342# => v:=mcause;
      when 16#343# => v:=mtval;
      when 16#344# => v:=mip;
      when 16#3a0# to 16#3af# =>
        for byte_index in 0 to 3 loop
          ci:=4*(number-16#3a0#)+byte_index;
          if ci<PMP_ENTRIES then v(8*byte_index+7 downto 8*byte_index):=pmp_config(ci);end if;
        end loop;
      when 16#3b0# to 16#3ef# =>
        ci:=number-16#3b0#;if ci<PMP_ENTRIES then v:=pmp_address(ci);end if;
      when 16#b00# | 16#c00# => v:=std_logic_vector(cycle_counter(31 downto 0));
      when 16#b80# | 16#c80# => v:=std_logic_vector(cycle_counter(63 downto 32));
      when 16#c01# => v:=time_value(31 downto 0);
      when 16#c81# => v:=time_value(63 downto 32);
      when 16#b02# | 16#c02# => v:=std_logic_vector(inst_counter(31 downto 0));
      when 16#b82# | 16#c82# => v:=std_logic_vector(inst_counter(63 downto 32));
      when 16#b03# to 16#b06# => v:=std_logic_vector(hpm(number-16#b03#)(31 downto 0));
      when 16#b83# to 16#b86# => v:=std_logic_vector(hpm(number-16#b83#)(63 downto 32));
      when 16#c03# to 16#c06# => v:=std_logic_vector(hpm(number-16#c03#)(31 downto 0));
      when 16#c83# to 16#c86# => v:=std_logic_vector(hpm(number-16#c83#)(63 downto 32));
      when 16#b07# to 16#b1f# | 16#b87# to 16#b9f# |
           16#c07# to 16#c1f# | 16#c87# to 16#c9f# => null;
      when 16#f11# | 16#f12# | 16#f14# | 16#f15# => null;
      when 16#f13# => v:=x"00000001";
      when others => legal:=false;
    end case;
    if unsigned(mode)<unsigned(csr_address(9 downto 8)) then legal:=false;end if;
    if csr_write='1' and csr_address(11 downto 10)="11" then legal:=false;end if;
    if (number>=16#c00# and number<=16#c1f#) or (number>=16#c80# and number<=16#c9f#) then
      ci:=number mod 128;
      if mode/="11" and mcounteren(ci)='0' then legal:=false;end if;
      if mode="00" and scounteren(ci)='0' then legal:=false;end if;
    end if;
    read_value<=v;bad<=flag(csr_valid='1' and not legal);
    base:=v;
    -- SEIP's external input is visible on read but excluded from CSRRS/CSRRC's
    -- write calculation, so a bit-set operation cannot latch an external level.
    if number=16#344# then base:=sw_pending;end if;
    case csr_op is
      when "01" => w:=csr_source;
      when "10" => w:=base or csr_source;
      when "11" => w:=base and not csr_source;
      when others => w:=base;
    end case;
    write_value<=w;
  end process;
  process(clk)
    variable n,index:natural;variable v:word_t;
    variable config_byte:std_logic_vector(7 downto 0);variable locked:boolean;
  begin
    if rising_edge(clk) then
      if resetn='0' then
        mode<="11";status<=(others=>'0');medeleg<=(others=>'0');mideleg<=(others=>'0');mie<=(others=>'0');sw_pending<=(others=>'0');
        mtvec<=(others=>'0');stvec<=(others=>'0');mepc<=(others=>'0');sepc<=(others=>'0');mcause<=(others=>'0');scause<=(others=>'0');
        mtval<=(others=>'0');stval<=(others=>'0');mscratch<=(others=>'0');sscratch<=(others=>'0');satp<=(others=>'0');
        mcounteren<=(others=>'0');scounteren<=(others=>'0');inhibit<=(others=>'0');
        cycle_counter<=(others=>'0');inst_counter<=(others=>'0');hpm<=(others=>(others=>'0'));selectors<=(others=>0);
        pmp_config<=(others=>(others=>'0'));pmp_address<=(others=>(others=>'0'));
      else
        if inhibit(0)='0' then cycle_counter<=cycle_counter+1;end if;
        if inhibit(2)='0' and retired='1' then inst_counter<=inst_counter+1;end if;
        for k in 0 to 3 loop
          if inhibit(k+3)='0' and selectors(k)>0 then
            if events(selectors(k)-1)='1' then hpm(k)<=hpm(k)+1;end if;
          end if;
        end loop;
        if trap_valid='1' then
          v:=trap_cause;v(31):=trap_interrupt;
          if to_supervisor='1' then
            sepc<=trap_pc and x"fffffffc";scause<=v;stval<=trap_tval;
            status(5)<=status(1);status(1)<='0';status(8)<=mode(0);mode<="01";
          else
            mepc<=trap_pc and x"fffffffc";mcause<=v;mtval<=trap_tval;
            status(7)<=status(3);status(3)<='0';status(12 downto 11)<=mode;mode<="11";
          end if;
        elsif mret='1' and bad_return='0' then
          mode<=status(12 downto 11);status(3)<=status(7);status(7)<='1';status(12 downto 11)<="00";
          if status(12 downto 11)/="11" then status(17)<='0';end if;
        elsif sret='1' and bad_return='0' then
          mode<='0'&status(8);status(1)<=status(5);status(5)<='1';status(8)<='0';status(17)<='0';
        elsif csr_valid='1' and csr_commit='1' and csr_write='1' and bad='0' then
          n:=to_integer(unsigned(csr_address));v:=write_value;
          case n is
            when 16#100# => status<=(status and not SSTATUS_MASK) or (v and SSTATUS_MASK);
            when 16#104# => mie<=(mie and not mideleg) or (v and mideleg and INTERRUPT_MASK);
            when 16#105# => stvec<=vector_warl(v);
            when 16#106# => scounteren<=v and x"0000007f";
            when 16#140# => sscratch<=v;
            when 16#141# => sepc<=v and x"fffffffc";
            when 16#142# => scause<=v;
            when 16#143# => stval<=v;
            when 16#144# => sw_pending(1)<=(v(1) and mideleg(1)) or (sw_pending(1) and not mideleg(1));
            when 16#180# =>
              if SV32_SUPPORTED then satp<=v;
              elsif v(31)='0' then satp<=(others=>'0');end if;
            when 16#300# =>
              v:=v and MSTATUS_MASK;if v(12 downto 11)="10" then v(12 downto 11):="11";end if;status<=v;
            when 16#302# => medeleg<=v and EXCEPTION_MASK;
            when 16#303# => mideleg<=v and DELEG_INTERRUPT_MASK;
            when 16#304# => mie<=v and INTERRUPT_MASK;
            when 16#305# => mtvec<=vector_warl(v);
            when 16#306# => mcounteren<=v and x"0000007f";
            when 16#320# => inhibit<=v and x"0000007d";
            when 16#323# to 16#326# =>
              if unsigned(v)<=4 then selectors(n-16#323#)<=to_integer(unsigned(v));else selectors(n-16#323#)<=0;end if;
            when 16#340# => mscratch<=v;
            when 16#341# => mepc<=v and x"fffffffc";
            when 16#342# => mcause<=v;
            when 16#343# => mtval<=v;
            when 16#344# => sw_pending<=v and DELEG_INTERRUPT_MASK;
            when 16#3a0# to 16#3af# =>
              for byte_index in 0 to 3 loop
                index:=4*(n-16#3a0#)+byte_index;
                if index<PMP_ENTRIES then
                  if pmp_config(index)(7)='0' then
                    config_byte:=v(8*byte_index+7 downto 8*byte_index) and x"9f";
                    if config_byte(0)='0' then config_byte(1):='0';end if;
                    pmp_config(index)<=config_byte;
                  end if;
                end if;
              end loop;
            when 16#3b0# to 16#3ef# =>
              index:=n-16#3b0#;
              if index<PMP_ENTRIES then
                locked:=pmp_config(index)(7)='1';
                if index+1<PMP_ENTRIES then
                  if pmp_config(index+1)(7)='1' and pmp_config(index+1)(4 downto 3)="01" then locked:=true;end if;
                end if;
                if not locked then pmp_address(index)<=v;end if;
              end if;
            when 16#b00# => cycle_counter<=cycle_counter(63 downto 32)&unsigned(v);
            when 16#b80# => cycle_counter<=unsigned(v)&cycle_counter(31 downto 0);
            when 16#b02# => inst_counter<=inst_counter(63 downto 32)&unsigned(v);
            when 16#b82# => inst_counter<=unsigned(v)&inst_counter(31 downto 0);
            when 16#b03# to 16#b06# => hpm(n-16#b03#)<=hpm(n-16#b03#)(63 downto 32)&unsigned(v);
            when 16#b83# to 16#b86# => hpm(n-16#b83#)<=unsigned(v)&hpm(n-16#b83#)(31 downto 0);
            when others => null;
          end case;
        end if;
      end if;
    end if;
  end process;
end architecture;
