-- CPU -> optional physical caches -> arbiter -> AXI -> real CLINT/PLIC RTL.
-- Only ROM/tohost/source injection are fixture devices; no PS/DDR is modeled.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_boot is generic(USE_CACHE:boolean:=true);end;
architecture test of tb_boot is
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
  signal retire_valid:std_logic;signal retire_pc,last_pc:word_t:=(others=>'0');
  function target(a:word_t) return natural is begin
    if a(31 downto 16)=x"0200" then return 1;
    elsif a(31 downto 26)="010000" then return 2;else return 0;end if;
  end;
begin
  clk<=not clk after 10 ns;resetn<='1' after 70 ns;
  cpu:entity work.rv32_ooo_core generic map(PRIVILEGED_ENABLE=>true,MMU_ENABLE=>true)
    port map(clk,resetn,iv,ia,ir,id,ie,dv,dw,da,wd,ws,dr,dd,de,halt,fp,fc,
      retire_valid,retire_pc,open,open,open,cycles,retired,open,open,ici,msip,mtip,meip,seip,time_value);
  cached:if USE_CACHE generate
    ic:entity work.rv32_cache generic map(INDEX_BITS=>6)
      port map(clk,resetn,ici,iv,'0',ia,x"00000000","0000",ir,id,ie,liv,open,lia,open,open,lir,lid,lie,open,open);
    dc:entity work.rv32_cache generic map(INDEX_BITS=>6)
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
  aw_gate<='1';w_gate<='1';ar_gate<='1';b_gate<='1';r_gate<='1';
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
  timer:entity work.rv32_clint_axi generic map(CLK_HZ=>50000000,TIME_HZ=>1000000)
    port map(clk,resetn,aw,awprot,sav(1),sawready(1),axi_wdata,strobe,swv(1),swready(1),bp(1),sbv(1),sbr(1),
    ar,arprot,sarv(1),sarready(1),rdata(1),rp(1),srv(1),srr(1),msip,mtip,time_value);
  interrupt_controller:entity work.rv32_plic_axi
    port map(clk,resetn,aw,awprot,sav(2),sawready(2),axi_wdata,strobe,swv(2),swready(2),bp(2),sbv(2),sbr(2),
    ar,arprot,sarv(2),sarready(2),rdata(2),rp(2),srv(2),srr(2),sources,meip,seip);
  -- Behavioral physical RAM and UART register model, not a PS DDR/serial model.
  process(clk,ma,mv,mw)
    type ram_t is array(0 to 524287) of integer;
    type small_t is array(0 to 2047) of integer;
    type uart_t is array(0 to 7) of word_t;
    variable ram:ram_t:=(others=>0);variable boot,payload,dtb:small_t:=(others=>0);
    variable uart:uart_t:=(others=>(others=>'0'));
    variable initialized:boolean:=false;variable l:line;variable value:word_t;variable n,index:natural;
    file f:text;file console:text open write_mode is "console.log";
    variable textline,consoleline:line;
    procedure load(name:string;variable memory:inout small_t) is
    begin file_open(f,name,read_mode);n:=0;
      while not endfile(f) loop readline(f,l);hread(l,value);memory(n):=to_integer(signed(value));n:=n+1;end loop;file_close(f);
    end;
  begin
    if not initialized then
      file_open(f,"firmware.hex",read_mode);n:=0;
      while not endfile(f) loop readline(f,l);hread(l,value);ram(n):=to_integer(signed(value));n:=n+1;end loop;file_close(f);
      load("boot.hex",boot);load("payload.hex",payload);load("dtb.hex",dtb);initialized:=true;
    end if;
    value:=(others=>'0');
    if ma(31 downto 21)=std_logic_vector(to_unsigned(16#40#,11)) then
      index:=to_integer(unsigned(ma(20 downto 2)));value:=std_logic_vector(to_signed(ram(index),32));
      if rising_edge(clk) and mv='1' and mw='1' then
        for b in 0 to 3 loop if mst(b)='1' then value(8*b+7 downto 8*b):=md(8*b+7 downto 8*b);end if;end loop;
        ram(index):=to_integer(signed(value));
      end if;
    elsif ma(31 downto 13)=std_logic_vector(to_unsigned(16#7000#,19)) then
      value:=std_logic_vector(to_signed(dtb(to_integer(unsigned(ma(12 downto 2)))),32));
    elsif ma(31 downto 13)=std_logic_vector(to_unsigned(16#4200#,19)) then
      value:=std_logic_vector(to_signed(payload(to_integer(unsigned(ma(12 downto 2)))),32));
    elsif ma(31 downto 13)=std_logic_vector(to_unsigned(8,19)) then
      value:=std_logic_vector(to_signed(boot(to_integer(unsigned(ma(12 downto 2)))),32));
    elsif ma(31 downto 5)=std_logic_vector(to_unsigned(16#800080#,27)) then
      index:=to_integer(unsigned(ma(4 downto 2)));value:=uart(index);
      if index=5 then value:=x"00000060";elsif index=2 then value:=x"00000001";end if;
      if rising_edge(clk) and mv='1' and mw='1' then
        uart(index):=md;
        if index=0 and uart(3)(7)='0' then
          if md(7 downto 0)=x"0a" then
            writeline(console,consoleline);writeline(output,textline);
          elsif md(7 downto 0)/=x"0d" then
            write(consoleline,character'val(to_integer(unsigned(md(7 downto 0)))));
            write(textline,character'val(to_integer(unsigned(md(7 downto 0)))));
          end if;
        end if;
      end if;
    elsif ma=x"03000000" then
      if rising_edge(clk) and mv='1' and mw='1' then
        assert md=x"00000001" report "SBI payload failed "&to_hstring(md) severity failure;
        report "BOOT_PASS unmodified OpenSBI -> checked S-mode SBI payload, cycles="&integer'image(ticks);finish;
      end if;
    elsif mv='1' then
      assert false report "boot memory unmapped "&to_hstring(ma)&" last PC="&to_hstring(last_pc)&" fault="&to_hstring(fp)&" cause="&to_hstring(fc) severity failure;
    end if;
    mq<=value;
  end process;
  process(clk) begin
    if rising_edge(clk) and resetn='1' then
      ticks<=ticks+1;
      if retire_valid='1' then last_pc<=retire_pc;end if;
      if ticks mod 100000=0 then report "BOOT_PROGRESS cycles="&integer'image(ticks)&" PC="&to_hstring(last_pc)&" fault="&to_hstring(fp)&" cause="&to_hstring(fc);end if;
      assert ticks<100000000 report "boot timeout PC="&to_hstring(last_pc)&" fault="&to_hstring(fp)&" cause="&to_hstring(fc) severity failure;
    end if;
  end process;
end architecture;
