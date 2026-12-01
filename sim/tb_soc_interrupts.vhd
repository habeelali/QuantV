-- CPU -> optional physical caches -> arbiter -> AXI -> real CLINT/PLIC RTL.
-- Only ROM/tohost/source injection are fixture devices; no PS/DDR is modeled.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_soc_interrupts is generic(USE_CACHE:boolean:=true);end;
architecture test of tb_soc_interrupts is
  signal clk:std_logic:='0';signal resetn:std_logic:='0';signal ticks:natural:=0;
  signal iv,ir,ie,dv,dw,dr,de,ici,msip,mtip,meip,seip,halt:std_logic;
  signal ia,id,da,wd,dd,fp,fc:word_t;signal ws:std_logic_vector(3 downto 0);
  signal time_value,cycles,retired:std_logic_vector(63 downto 0);
  signal liv,lir,lie,ldv,ldw,ldr,lde:std_logic;signal lia,lid,lda,ldwd,ldrd:word_t;signal ldws:std_logic_vector(3 downto 0);
  signal qv,qw,qr,qe:std_logic;signal qa,qwd,qrd:word_t;signal qs:std_logic_vector(3 downto 0);
  signal aw,ar,axi_wdata,axi_rdata:word_t;signal awprot,arprot:std_logic_vector(2 downto 0);
  signal av,awr,wv,wr,bv,br,arv,arr,rv,rr:std_logic;signal strobe:std_logic_vector(3 downto 0);
  signal bresp,rresp:std_logic_vector(1 downto 0);
  type words_t is array(0 to 2) of word_t;type responses_t is array(0 to 2) of std_logic_vector(1 downto 0);
  signal rdata:words_t;signal bp,rp:responses_t;
  signal sav,sawready,swv,swready,sbv,sbr,sarv,sarready,srv,srr:std_logic_vector(0 to 2);
  signal aw_gate,w_gate,ar_gate,b_gate,r_gate:std_logic;signal wsel,rsel:natural range 0 to 2;
  signal mv,mw:std_logic;signal ma,md,mq:word_t;signal mst:std_logic_vector(3 downto 0);
  signal sources:std_logic_vector(7 downto 0):=(others=>'0');
  type rom_t is array(0 to 2047) of word_t;signal rom:rom_t:=(others=>x"00000013");
  function target(a:word_t) return natural is begin
    if a(31 downto 16)=x"0200" then return 1;
    elsif a(31 downto 26)="010000" then return 2;else return 0;end if;
  end;
begin
  clk<=not clk after 5 ns;resetn<='1' after 35 ns;
  process file f:text open read_mode is "program.hex";variable l:line;variable v:word_t;variable n:natural:=0;
  begin while not endfile(f) loop readline(f,l);hread(l,v);rom(n)<=v;n:=n+1;end loop;wait;end process;
  cpu:entity work.rv32_ooo_core generic map(PRIVILEGED_ENABLE=>true,MMU_ENABLE=>true,
    ATOMIC_BASE=>x"00000000",ATOMIC_MASK=>x"fff00000")
    port map(clk,resetn,iv,ia,ir,id,ie,dv,dw,da,wd,ws,dr,dd,de,halt,fp,fc,
      open,open,open,open,open,cycles,retired,open,open,ici,msip,mtip,meip,seip,time_value);
  cached:if USE_CACHE generate
    ic:entity work.rv32_cache generic map(INDEX_BITS=>2,CACHE_BASE=>x"00000000",CACHE_MASK=>x"fff00000")
      port map(clk,resetn,ici,iv,'0',ia,x"00000000","0000",ir,id,ie,liv,open,lia,open,open,lir,lid,lie,open,open);
    dc:entity work.rv32_cache generic map(INDEX_BITS=>2,CACHE_BASE=>x"00000000",CACHE_MASK=>x"fff00000")
      port map(clk,resetn,'0',dv,dw,da,wd,ws,dr,dd,de,ldv,ldw,lda,ldwd,ldws,ldr,ldrd,lde,open,open);
  end generate;
  uncached:if not USE_CACHE generate
    liv<=iv;lia<=ia;ir<=lir;id<=lid;ie<=lie;
    ldv<=dv;ldw<=dw;lda<=da;ldwd<=wd;ldws<=ws;dr<=ldr;dd<=ldrd;de<=lde;
  end generate;
  arb:entity work.rv32_mem_arbiter port map(clk,resetn,liv,lia,lir,lid,lie,ldv,ldw,lda,ldwd,ldws,ldr,ldrd,lde,qv,qw,qa,qwd,qs,qr,qrd,qe);
  bridge:entity work.rv32_axi_bridge port map(clk,resetn,qv,qw,qa,qwd,qs,qr,qrd,qe,
    aw,awprot,av,awr,axi_wdata,strobe,wv,wr,bresp,bv,br,ar,arprot,arv,arr,axi_rdata,rresp,rv,rr);
  wsel<=target(aw);rsel<=target(ar);
  aw_gate<=flag(ticks mod 3=0);w_gate<=flag(ticks mod 5=1);ar_gate<=flag(ticks mod 4=2);
  b_gate<=flag(ticks mod 3=1);r_gate<=flag(ticks mod 3=2);
  awr<=sawready(wsel) and aw_gate;wr<=swready(wsel) and w_gate;
  bv<=sbv(wsel) and b_gate;bresp<=bp(wsel);
  arr<=sarready(rsel) and ar_gate;rv<=srv(rsel) and r_gate;rresp<=rp(rsel);axi_rdata<=rdata(rsel);
  gen:for k in 0 to 2 generate
    sav(k)<=av and aw_gate when wsel=k else '0';swv(k)<=wv and w_gate when wsel=k else '0';
    sbr(k)<=br and b_gate when wsel=k else '0';sarv(k)<=arv and ar_gate when rsel=k else '0';
    srr(k)<=rr and r_gate when rsel=k else '0';
  end generate;
  memory:entity work.rv32_axi_regs port map(clk,resetn,aw,awprot,sav(0),sawready(0),axi_wdata,strobe,swv(0),swready(0),bp(0),sbv(0),sbr(0),
    ar,arprot,sarv(0),sarready(0),rdata(0),rp(0),srv(0),srr(0),mv,mw,ma,md,mst,mq);
  timer:entity work.rv32_clint_axi generic map(CLK_HZ=>100,TIME_HZ=>10)
    port map(clk,resetn,aw,awprot,sav(1),sawready(1),axi_wdata,strobe,swv(1),swready(1),bp(1),sbv(1),sbr(1),
    ar,arprot,sarv(1),sarready(1),rdata(1),rp(1),srv(1),srr(1),msip,mtip,time_value);
  interrupt_controller:entity work.rv32_plic_axi
    port map(clk,resetn,aw,awprot,sav(2),sawready(2),axi_wdata,strobe,swv(2),swready(2),bp(2),sbv(2),sbr(2),
    ar,arprot,sarv(2),sarready(2),rdata(2),rp(2),srv(2),srr(2),sources,meip,seip);
  mq<=rom(to_integer(unsigned(ma(12 downto 2)))) when ma(31 downto 13)=std_logic_vector(to_unsigned(8,19)) else x"00000000";
  process(clk) begin
    if rising_edge(clk) and resetn='1' then
      ticks<=ticks+1;
      assert halt='0' report "unexpected CPU halt" severity failure;
      if mv='1' and mw='1' then
        if ma=x"03000000" then sources<=md(7 downto 0);
        elsif ma=x"00021000" then
          assert md=x"00000001" report "interrupt firmware failed code="&to_hstring(md)&" fault="&to_hstring(fp)&" cause="&to_hstring(fc) severity failure;
          report "SOC_INTERRUPTS_PASS retires="&integer'image(to_integer(unsigned(retired)))&" cycles="&integer'image(ticks);finish;
        else assert false report "unexpected fixture store "&to_hstring(ma) severity failure;end if;
      end if;
      assert ticks<100000 report "interrupt firmware timeout fault="&to_hstring(fp)&" cause="&to_hstring(fc) severity failure;
    end if;
  end process;
end architecture;

entity tb_soc_interrupts_uncached is end;
architecture test of tb_soc_interrupts_uncached is begin
  testbench:entity work.tb_soc_interrupts generic map(USE_CACHE=>false);
end architecture;
