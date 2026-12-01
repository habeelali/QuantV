library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_mmu is end;
architecture test of tb_mmu is
  signal clk:std_logic:='0';signal resetn,flush,summ,mxr,iv,ir,ie,ipf,dv,dr,de,dpf,da,mv,mw,mr,me,busy,lock:std_logic:='0';
  signal satp,iva,dva,ma,md,mdata,imiss,dmiss:word_t:=(others=>'0');
  signal ipa,dpa:std_logic_vector(33 downto 0);
  signal ipriv,dpriv,dkind:std_logic_vector(1 downto 0):="01";signal dsize:std_logic_vector(2 downto 0):="010";
  signal cfg:pmp_cfg_array_t(0 to 7):=(others=>x"00");signal pa:pmp_addr_array_t(0 to 7):=(others=>x"00000000");
  type memory_t is array(0 to 16383) of word_t;
  signal memory:memory_t:=(others=>(others=>'0'));
  signal setup_write:std_logic:='0';signal setup_address,setup_value,error_address:word_t:=(others=>'0');
  signal error_flags:std_logic_vector(7 downto 0):=(others=>'0');
  signal ticks,reads,writes:natural:=0;
begin
  clk<=not clk after 5 ns;
  dut:entity work.rv32_mmu generic map(TLB_BITS=>2,RAM_BASE=>x"00000000",RAM_MASK=>x"fff00000")
    port map(clk,resetn,flush,satp,summ,mxr,iv,iva,ipriv,ir,ipa,ie,ipf,
      dv,dva,dpriv,dkind,dsize,da,dr,dpa,de,dpf,cfg,pa,mv,mw,ma,md,mr,mdata,me,busy,lock,imiss,dmiss);
  mr<=mv when ticks mod 3=0 else '0';
  mdata<=memory(to_integer(unsigned(ma(15 downto 2))));
  me<='1' when ma(31 downto 16)/=x"0002" or (ma=error_address and
    ((mw='0' and error_flags(0)='1') or (mw='1' and error_flags(1)='1'))) else '0';
  process(clk)
    variable held:boolean:=false;variable old_address,old_data:word_t;variable old_write:std_logic;
  begin
    if rising_edge(clk) then
      ticks<=ticks+1;
      if resetn='0' then held:=false;
      else
        if held then assert mv='1' and ma=old_address and md=old_data and mw=old_write report "MMU withdrew/changed stalled PTE request" severity failure;end if;
        held:=mv='1' and mr='0';old_address:=ma;old_data:=md;old_write:=mw;
        if mv='1' then assert lock='1' report "page walk lost memory ownership" severity failure;end if;
        if mv='1' and mr='1' then
          if mw='1' then
            writes<=writes+1;
            if me='0' then memory(to_integer(unsigned(ma(15 downto 2))))<=md;end if;
          else reads<=reads+1;end if;
        end if;
        if setup_write='1' then memory(to_integer(unsigned(setup_address(15 downto 2))))<=setup_value;end if;
      end if;
    end if;
  end process;
  process
    file vectors:text open read_mode is "mmu.txt";
    variable l:line;variable command,port_id,p,k,s,a,f,e,pf,nr,nw,index,cbyte:std_logic_vector(7 downto 0);
    variable address,value,root,leaf_address,new_pte:word_t;
    variable physical,old_pa,new_pa:std_logic_vector(33 downto 0);
    variable checks,start_reads,start_writes,cycles:natural:=0;
    variable got_i,got_d:boolean;
    procedure trans(port_number:natural;address,root:word_t;privilege,access_kind:std_logic_vector(1 downto 0);
      access_size:std_logic_vector(2 downto 0);atomic_access:std_logic;flags:std_logic_vector(7 downto 0);
      expected_pa:std_logic_vector(33 downto 0);expected_error,expected_page:std_logic;expected_reads,expected_writes:natural) is
      variable count,r0,w0:natural:=0;
    begin
      wait until falling_edge(clk);satp<=root;summ<=flags(0);mxr<=flags(1);
      if port_number=0 then iv<='1';iva<=address;ipriv<=privilege;
      else dv<='1';dva<=address;dpriv<=privilege;dkind<=access_kind;dsize<=access_size;da<=atomic_access;end if;
      r0:=reads;w0:=writes;
      loop
        wait until rising_edge(clk);count:=count+1;assert count<150 report "MMU response timeout" severity failure;
        if (port_number=0 and ir='1') or (port_number=1 and dr='1') then exit;end if;
      end loop;
      if port_number=0 then
        assert ie=expected_error and ipf=expected_page report "instruction MMU fault type mismatch va="&to_hstring(address) severity failure;
        if expected_error='0' then assert ipa=expected_pa report "instruction translation mismatch va="&to_hstring(address)&" got="&to_hstring(ipa)&" expected="&to_hstring(expected_pa) severity failure;end if;
        iv<='0';
      else
        assert de=expected_error and dpf=expected_page report "data MMU fault type mismatch va="&to_hstring(address) severity failure;
        if expected_error='0' then assert dpa=expected_pa report "data translation mismatch va="&to_hstring(address)&" got="&to_hstring(dpa)&" expected="&to_hstring(expected_pa) severity failure;end if;
        dv<='0';
      end if;
      assert reads=r0+expected_reads and writes=w0+expected_writes
        report "MMU PTE transaction mismatch got reads="&integer'image(reads-r0)&" writes="&integer'image(writes-w0)&" expected "&integer'image(expected_reads)&"/"&integer'image(expected_writes) severity failure;
      checks:=checks+1;wait until falling_edge(clk);
    end;
  begin
    wait until falling_edge(clk);resetn<='1';
    while not endfile(vectors) loop
      readline(vectors,l);hread(l,command);
      case command is
        when x"00" =>
          hread(l,address);hread(l,value);wait until falling_edge(clk);
          setup_address<=address;setup_value<=value;setup_write<='1';
          wait until rising_edge(clk);wait until falling_edge(clk);setup_write<='0';
        when x"01" =>
          hread(l,index);hread(l,value);hread(l,cbyte);wait until falling_edge(clk);
          cfg(to_integer(unsigned(index)))<=cbyte;pa(to_integer(unsigned(index)))<=value;wait until falling_edge(clk);
        when x"02" =>
          wait until falling_edge(clk);flush<='1';wait until rising_edge(clk);wait until falling_edge(clk);flush<='0';
        when x"03" => hread(l,address);hread(l,f);error_address<=address;error_flags<=f;wait until falling_edge(clk);
        when x"04" =>
          hread(l,address);hread(l,value);wait for 1 ns;
          assert memory(to_integer(unsigned(address(15 downto 2))))=value report "PTE A/D update mismatch at "&to_hstring(address) severity failure;
        when x"10" =>
          hread(l,port_id);hread(l,address);hread(l,root);hread(l,p);hread(l,k);hread(l,s);hread(l,a);hread(l,f);
          hread(l,physical);hread(l,e);hread(l,pf);hread(l,nr);hread(l,nw);
          trans(to_integer(unsigned(port_id)),address,root,p(1 downto 0),k(1 downto 0),s(2 downto 0),a(0),f,
            physical,e(0),pf(0),to_integer(unsigned(nr)),to_integer(unsigned(nw)));
        when x"20" =>
          wait until falling_edge(clk);satp<=x"80000020";summ<='0';mxr<='0';
          iv<='1';iva<=x"40000000";ipriv<="01";dv<='1';dva<=x"40001000";dpriv<="01";dkind<="01";dsize<="010";da<='0';
          got_i:=false;got_d:=false;cycles:=0;start_reads:=reads;start_writes:=writes;
          loop
            wait until rising_edge(clk);cycles:=cycles+1;assert cycles<200 report "concurrent translation deadlock" severity failure;
            if dr='1' and not got_d then
              assert not got_i report "walker did not prioritize data miss" severity failure;
              assert de='0' and dpa="00"&x"00025000" severity failure;dv<='0';got_d:=true;
            end if;
            if ir='1' and not got_i then
              assert got_d and ie='0' and ipa="00"&x"00024000" severity failure;iv<='0';got_i:=true;
            end if;
            exit when got_i and got_d;
          end loop;
          assert reads=start_reads+4 and writes=start_writes severity failure;checks:=checks+2;wait until falling_edge(clk);
        when x"21" =>
          hread(l,leaf_address);hread(l,new_pte);hread(l,old_pa);hread(l,new_pa);
          wait until falling_edge(clk);satp<=x"80000020";iv<='1';iva<=x"40000000";ipriv<="01";summ<='0';mxr<='0';
          loop wait until rising_edge(clk);exit when mv='1' and mr='1' and ma=leaf_address;end loop;
          wait until falling_edge(clk);flush<='1';setup_write<='1';setup_address<=leaf_address;setup_value<=new_pte;
          wait until rising_edge(clk);wait until falling_edge(clk);flush<='0';setup_write<='0';
          loop wait until rising_edge(clk);exit when ir='1';end loop;
          assert ie='0' and ipa=old_pa report "in-flight translation failed to drain" severity failure;
          iv<='0';checks:=checks+1;wait until falling_edge(clk);
          trans(0,x"40000000",x"80000020","01","00","010",'0',x"00",new_pa,'0','0',2,0);
        when others => assert false report "unknown MMU vector command" severity failure;
      end case;
    end loop;
    report "MMU_PASS checks="&integer'image(checks)&" PTE reads="&integer'image(reads)&" writes="&integer'image(writes);finish;
  end process;
  process begin wait for 2 ms;assert false report "MMU suite timeout" severity failure;end process;
end architecture;
