library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_core is generic(BUS_AXI:boolean:=false;PREDICTION:boolean:=true;USE_CACHE:boolean:=false;
  PRIVILEGE:boolean:=false;SELF_CHECK:boolean:=false;VIRTUAL_MEMORY:boolean:=false); end;
architecture test of tb_core is
  type memory_t is array(0 to 2047) of word_t;
  type ram_t is array(0 to 16383) of word_t;
  signal rom:memory_t:=(others=>x"00000013");
  signal ram:ram_t:=(others=>(others=>'0'));
  signal clk:std_logic:='0';signal resetn:std_logic:='0';
  signal iv,ir,ie,dv,dw,dr,de,halt,rv:std_logic;
  signal ia,id,da,wd,dd,fp,fc,rp,ri,rdt:word_t;
  signal ws:std_logic_vector(3 downto 0);signal rr:std_logic_vector(4 downto 0);
  signal cy,ret,st,mp:std_logic_vector(63 downto 0);
  signal ticks:natural:=0;
  signal delay:natural range 0 to 12:=0;
  signal qv,qw,qr,qe:std_logic;
  signal qa,qwd,qrd:word_t;signal qs:std_logic_vector(3 downto 0);
  signal awa,wdata,ara,rdata:word_t;signal awp,arp:std_logic_vector(2 downto 0);
  signal awv,awr,wv,wr,bv,br,arv,arr,rvalid,rrdy:std_logic:='0';
  signal wstrb:std_logic_vector(3 downto 0);signal bresp,rresp:std_logic_vector(1 downto 0):="00";
  signal captured_aw,captured_w:word_t:=(others=>'0');
  signal captured_strobe:std_logic_vector(3 downto 0):=(others=>'0');
  signal liv,lir,lie,ldv,ldw,ldr,lde:std_logic;
  signal lia,lid,lda,ldwd,ldrd:word_t;
  signal ldws:std_logic_vector(3 downto 0);
  signal ih,im,dh,dm:std_logic_vector(63 downto 0);
  signal ici:std_logic;
  signal softirq:std_logic;
  signal ihint,dhint:word_t;
  -- Burst fills and posted writes (rv32_axi_bridge).
  signal lib,ldb,qb,ql,rlast,wlast,wce:std_logic:='0';
  signal arlen,awlen:std_logic_vector(7 downto 0);
  -- Write queue: up to 16 writes of up to 8 beats (AW address/length, then W
  -- beats in order), retired at B.
  type queue_words_t is array(0 to 15) of word_t;
  type queue_lens_t is array(0 to 15) of natural;
  type beat_words_t is array(0 to 127) of word_t;
  type beat_strobes_t is array(0 to 127) of std_logic_vector(3 downto 0);
  signal aw_queue:queue_words_t:=(others=>(others=>'0'));
  signal len_queue:queue_lens_t:=(others=>0);
  signal w_queue:beat_words_t:=(others=>(others=>'0'));
  signal s_queue:beat_strobes_t:=(others=>(others=>'0'));
begin
  clk<=not clk after 5 ns;
  resetn<='1' after 35 ns;
  softirq<=ram(1025)(0) when SELF_CHECK else '0';
  dut:entity work.rv32_ooo_core generic map(PREDICT_ENABLE=>PREDICTION,PRIVILEGED_ENABLE=>PRIVILEGE,MMU_ENABLE=>VIRTUAL_MEMORY,
      ATOMIC_BASE=>x"00000000",ATOMIC_MASK=>x"fff00000",LOAD_OOO_BASE=>x"00020000",LOAD_OOO_MASK=>x"ffff0000") port map(clk,resetn,iv,ia,ir,id,ie,dv,dw,da,wd,ws,dr,dd,de,
      halt,fp,fc,rv,rp,ri,rdt,rr,cy,ret,st,mp,ici,irq_msip=>softirq,i_hint=>ihint,d_hint=>dhint,dstore_empty=>wce);
  cache_pair:if USE_CACHE generate
    icache:entity work.rv32_cache generic map(INDEX_BITS=>2,CACHE_BASE=>x"00000000",CACHE_MASK=>x"fff00000")
      port map(clk,resetn,ici,iv,'0',ia,x"00000000","0000",ir,id,ie,
        liv,open,lia,open,open,lir,lid,lie,ih,im,req_hint=>ihint,mem_burst=>lib);
    dcache:entity work.rv32_cache
      generic map(INDEX_BITS=>2,CACHE_BASE=>x"00000000",CACHE_MASK=>x"fff00000",
        WRITE_COMBINE=>true,COMBINE_BASE=>x"00020000",COMBINE_MASK=>x"ffff0000",FLUSH_IDLE=>3)
      port map(clk,resetn,'0',dv,dw,da,wd,ws,dr,dd,de,ldv,ldw,lda,ldwd,ldws,ldr,ldrd,lde,dh,dm,req_hint=>dhint,mem_burst=>ldb,wc_empty=>wce,
        flush_request=>liv);
  end generate;
  no_cache:if not USE_CACHE generate
    wce<='1';
    liv<=iv;lia<=ia;ir<=lir;id<=lid;ie<=lie;
    ldv<=dv;ldw<=dw;lda<=da;ldwd<=wd;ldws<=ws;dr<=ldr;dd<=ldrd;de<=lde;
  end generate;
  -- Variable instruction and data latency. Requests must survive backpressure.
  native_bus:if not BUS_AXI generate
    -- Instruction fills wait for buffered combined writes (as the arbiter's i_hold).
    lir<=liv and wce when ticks mod 4/=1 else '0';
    lie<='0' when lia(31 downto 13)=std_logic_vector(to_unsigned(8,19)) or lia(31 downto 16)=x"0002" else '1';
    lid<=rom(to_integer(unsigned(lia(12 downto 2)))) when lia(16)='1' else ram(to_integer(unsigned(lia(15 downto 2))));
    ldr<=ldv when delay=7 else '0';
    lde<='0' when lda(31 downto 16)=x"0002" or lda(31 downto 13)=std_logic_vector(to_unsigned(8,19)) else '1';
    ldrd<=rom(to_integer(unsigned(lda(12 downto 2)))) when lda(16)='1' else ram(to_integer(unsigned(lda(15 downto 2))));
  end generate;
  axi_bus:if BUS_AXI generate
    arb:entity work.rv32_mem_arbiter_bd port map(clk,resetn,liv,lia,lir,lid,lie,ldv,ldw,lda,ldwd,ldws,ldr,ldrd,lde,qv,qw,qa,qwd,qs,qr,qrd,qe,
      i_burst=>lib,d_burst=>ldb,req_burst=>qb,req_last=>ql,fetch_allowed=>wce);
    -- The data RAM window is posted; ROM/unmapped writes keep precise errors.
    bridge:entity work.rv32_axi_bridge_bd generic map(BURST_LEN=>4,POST_BASE=>x"00020000",POST_MASK=>x"ffff0000")
      port map(clk,resetn,qv,qw,qa,qwd,qs,qr,qrd,qe,
      awa,awp,awv,awr,wdata,wstrb,wv,wr,bresp,bv,br,ara,arp,arv,arr,rdata,rresp,rvalid,rrdy,
      req_burst=>qb,req_last=>ql,m_axi_arlen=>arlen,m_axi_rlast=>rlast,m_axi_awlen=>awlen,m_axi_wlast=>wlast);
    awr<='1' when ticks mod 5=0 else '0';
    wr<='1' when ticks mod 7=2 else '0'; -- independently skew AW and W
    arr<='1' when ticks mod 3=0 else '0';
    -- AXI slave: a queue of up to 16 writes (AW and W matched in order, B
    -- in order) and one read at a time, single beat or INCR burst. Every
    -- accepted AW/W is checked against the native request it carries; every
    -- read beat against the native address of that beat (fills step by 4).
    -- No read may start while any write still awaits B.
    process(clk)
      variable aw_in,w_in,b_out:natural:=0; -- w_in: writes whose W beats are all in
      variable w_beat,beat_slot:natural:=0;
      variable got_ar,read_failed:boolean:=false;
      variable read_addr:word_t:=(others=>'0');
      variable beats,beat:natural:=0;
      variable response_delay:natural:=0;
      variable held_aw,held_w,held_ar:boolean:=false;
      variable prev_aw,prev_w,prev_ar:word_t;variable prev_s:std_logic_vector(3 downto 0);
      variable a:word_t;
      variable aw_list:queue_words_t:=(others=>(others=>'0')); -- same-cycle view of aw_queue
      variable len_list:queue_lens_t:=(others=>0);
      function mapped(x:word_t) return boolean is
      begin return x(31 downto 16)=x"0002" or x(31 downto 13)=std_logic_vector(to_unsigned(8,19));end;
    begin
      if rising_edge(clk) then
        if resetn='0' then
          aw_in:=0;w_in:=0;b_out:=0;w_beat:=0;got_ar:=false;response_delay:=0;bv<='0';rvalid<='0';rlast<='0';
          held_aw:=false;held_w:=false;held_ar:=false;
        else
          if held_aw then assert awv='1' and awa=prev_aw report "AXI AW unstable" severity failure;end if;
          if held_w then assert wv='1' and wdata=prev_w and wstrb=prev_s report "AXI W unstable" severity failure;end if;
          if held_ar then assert arv='1' and ara=prev_ar report "AXI AR unstable" severity failure;end if;
          held_aw:=awv='1' and awr='0';held_w:=wv='1' and wr='0';held_ar:=arv='1' and arr='0';
          prev_aw:=awa;prev_w:=wdata;prev_s:=wstrb;prev_ar:=ara;
          if awv='1' and awr='1' then
            assert aw_in-b_out<16 report "AXI write queue overflow" severity failure;
            assert qv='1' and qw='1' and qa=awa report "AXI AW differs from native request" severity failure;
            assert unsigned(awlen)=0 or (unsigned(awlen)=3 and awa(3 downto 0)="0000")
              report "AXI write burst is not one aligned 4-word line" severity failure;
            aw_queue(aw_in mod 16)<=awa;aw_list(aw_in mod 16):=awa;
            len_queue(aw_in mod 16)<=to_integer(unsigned(awlen));len_list(aw_in mod 16):=to_integer(unsigned(awlen));
            aw_in:=aw_in+1;
          end if;
          if wv='1' and wr='1' then
            -- W beats belong to the oldest write still missing beats. A W may
            -- precede its AW (AXI allows it); this bridge only does that for
            -- single-beat writes, burst data always follows its AW.
            if w_in>=aw_in then
              assert w_beat=0 and wlast='1' report "AXI burst W beat before its AW" severity failure;
              len_list(w_in mod 16):=0;
            end if;
            assert qv='1' and qw='1' and qwd=wdata and qs=wstrb report "AXI W differs from native request" severity failure;
            if w_beat>0 then
              a:=std_logic_vector(unsigned(aw_list(w_in mod 16))+to_unsigned(4*w_beat,32));
              assert qa=a report "AXI write burst beat differs from native address" severity failure;
            end if;
            assert (wlast='1')=(w_beat=len_list(w_in mod 16)) report "AXI WLAST misplaced" severity failure;
            beat_slot:=(w_in mod 16)*8+w_beat;
            w_queue(beat_slot)<=wdata;s_queue(beat_slot)<=wstrb;
            if w_beat=len_list(w_in mod 16) then w_beat:=0;w_in:=w_in+1;else w_beat:=w_beat+1;end if;
          end if;
          if arv='1' and arr='1' then
            assert not got_ar report "duplicate AR" severity failure;
            assert aw_in=b_out and w_in=b_out report "AXI read issued with writes outstanding" severity failure;
            assert unsigned(arlen)=0 or (unsigned(arlen)=3 and ara(3 downto 0)="0000")
              report "AXI burst is not one aligned 4-word line" severity failure;
            got_ar:=true;read_failed:=false;read_addr:=ara;beats:=to_integer(unsigned(arlen))+1;beat:=0;response_delay:=4;
          end if;
          -- B for the oldest complete write, after both channels arrived.
          if bv='0' and b_out<aw_in and b_out<w_in then
            bv<='1';bresp<="00";
            if not mapped(aw_list(b_out mod 16)) then bresp<="11";end if;
          end if;
          if bv='1' and br='1' then
            bv<='0';b_out:=b_out+1;
          end if;
          if got_ar and rvalid='0' then
            if response_delay>0 then response_delay:=response_delay-1;
            else
              a:=std_logic_vector(unsigned(read_addr)+to_unsigned(4*beat,32));
              rvalid<='1';rresp<="00";rlast<='0';if beat=beats-1 then rlast<='1';end if;
              if a(31 downto 13)=std_logic_vector(to_unsigned(8,19)) then
                rdata<=rom(to_integer(unsigned(a(12 downto 2))));
              elsif a(31 downto 16)=x"0002" then
                rdata<=ram(to_integer(unsigned(a(15 downto 2))));
              else rdata<=(others=>'0');rresp<="11";end if;
            end if;
          end if;
          if rvalid='1' and rrdy='1' then
            a:=std_logic_vector(unsigned(read_addr)+to_unsigned(4*beat,32));
            -- After an error beat the native request has ended; the rest drain.
            assert read_failed or (qv='1' and qw='0' and qa=a)
              report "AXI read address differs from native request" severity failure;
            if rresp/="00" then read_failed:=true;end if;
            rvalid<='0';beat:=beat+1;
            if beat=beats then got_ar:=false;rlast<='0';
            elsif (beat mod 3)=1 then response_delay:=1;end if; -- occasional gap between beats
          end if;
        end if;
      end if;
    end process;
  end generate;
  process(clk)
    file expected:text open read_mode is "expected.txt";
    file stores:text open read_mode is "stores.txt";
    file data:text open read_mode is "data.hex";
    file program:text open read_mode is "program.hex";
    variable l:line;variable ep,ei,ed,expected_fp,expected_fc:word_t;
    -- Out-of-order completion: retirements match a window of upcoming expected
    -- entries; only M-extension instructions and loads may be overtaken.
    type window_words_t is array(0 to 63) of word_t;
    type window_rds_t is array(0 to 63) of std_logic_vector(7 downto 0);
    variable w_pc,w_insn,w_data:window_words_t;variable w_rd:window_rds_t;
    variable w_count,hit:natural:=0;
    impure function is_m_op(insn:word_t) return boolean is
    begin return (insn(6 downto 0)="0110011" and insn(31 downto 25)="0000001") or insn(6 downto 0)="0000011";end;
    variable er:std_logic_vector(7 downto 0);variable ew:std_logic_vector(3 downto 0);
    variable init:boolean:=false;variable finished:natural:=0;
    variable retires,writes:natural:=0;
    variable held_i,held_d:boolean:=false;
    variable old_ia,old_da,old_wd:word_t;variable old_ws:std_logic_vector(3 downto 0);variable old_dw:std_logic;
    variable index:natural;
    variable b_count:natural:=0;
    variable reorders:natural:=0;
  begin
    if rising_edge(clk) then
      ticks<=ticks+1;
      if not init then
        if not SELF_CHECK then readline(expected,l);hread(l,expected_fp);hread(l,expected_fc);end if;init:=true;
        index:=0;
        while not endfile(data) loop readline(data,l);hread(l,ed);ram(index)<=ed;index:=index+1;end loop;
        index:=0;
        while not endfile(program) loop readline(program,l);hread(l,ed);rom(index)<=ed;index:=index+1;end loop;
      end if;
      if resetn='1' then
        if held_i then assert iv='1' and ia=old_ia report "fetch request changed while stalled" severity failure;end if;
        if held_d then assert dv='1' and da=old_da and wd=old_wd and ws=old_ws and dw=old_dw
          report "data request changed while stalled" severity failure;end if;
        held_i:=iv='1' and ir='0';old_ia:=ia;
        held_d:=dv='1' and dr='0';old_da:=da;old_wd:=wd;old_ws:=ws;old_dw:=dw;
        if not BUS_AXI then
          if ldv='1' then
            if ldr='1' then delay<=0;else delay<=delay+1;end if;
          else delay<=0;end if;
        end if;
        if dv='1' and dr='1' and dw='1' and de='0' then
          if not SELF_CHECK then
            assert not endfile(stores) report "unexpected store" severity failure;
            readline(stores,l);hread(l,ep);hread(l,ed);hread(l,ew);
            assert da=ep and wd=ed and ws=ew report "store mismatch at "&to_hstring(da)&" data "&to_hstring(wd)&" strobe "&to_hstring(ws)&
              " expected "&to_hstring(ep)&" "&to_hstring(ed)&" "&to_hstring(ew) severity failure;
          elsif da=x"00021000" then
            assert wd=x"00000001" and ws="1111" report "privilege firmware failed code="&to_hstring(wd)&" last fault PC="&to_hstring(fp)&" cause="&to_hstring(fc) severity failure;
            report "PRIVILEGE_PASS retires="&integer'image(retires)&" cycles="&integer'image(to_integer(unsigned(cy(30 downto 0))));finish;
          end if;
          writes:=writes+1;
        end if;
        -- Physical memory changes at the lower-bus completion, independently
        -- of the cache's later CPU-facing completion and golden store stream.
        if BUS_AXI then
          if bv='1' and br='1' then
            if bresp="00" then
              for n in 0 to len_queue(b_count mod 16) loop
                index:=to_integer(unsigned(aw_queue(b_count mod 16)(15 downto 2)))+n;
                for k in 0 to 3 loop if s_queue((b_count mod 16)*8+n)(k)='1' then
                  if aw_queue(b_count mod 16)(16)='1' then rom(index)(k*8+7 downto k*8)<=w_queue((b_count mod 16)*8+n)(k*8+7 downto k*8);
                  else ram(index)(k*8+7 downto k*8)<=w_queue((b_count mod 16)*8+n)(k*8+7 downto k*8);end if;
                end if;end loop;
              end loop;
            end if;
            b_count:=b_count+1;
          end if;
        elsif ldv='1' and ldr='1' and ldw='1' and lde='0' then
          index:=to_integer(unsigned(lda(15 downto 2)));
          for k in 0 to 3 loop if ldws(k)='1' then
            if lda(16)='1' then rom(index)(k*8+7 downto k*8)<=ldwd(k*8+7 downto k*8);
            else ram(index)(k*8+7 downto k*8)<=ldwd(k*8+7 downto k*8);end if;
          end if;end loop;
        end if;
        if rv='1' then
          if not SELF_CHECK then
            while w_count<64 and not endfile(expected) loop
              readline(expected,l);hread(l,ep);hread(l,ei);hread(l,er);hread(l,ed);
              w_pc(w_count):=ep;w_insn(w_count):=ei;w_rd(w_count):=er;w_data(w_count):=ed;w_count:=w_count+1;
            end loop;
            assert w_count>0 report "unexpected retirement "&to_hstring(rp) severity failure;
            hit:=w_count;
            for k in 0 to 63 loop
              if k<w_count and hit=w_count and w_pc(k)=rp and w_insn(k)=ri then hit:=k;end if;
            end loop;
            assert hit<w_count report "retirement identity mismatch actual "&to_hstring(rp)&" "&to_hstring(ri)&
              " expected "&to_hstring(w_pc(0))&" "&to_hstring(w_insn(0)) severity failure;
            for k in 0 to 63 loop
              if k<hit then assert is_m_op(w_insn(k)) report "instruction "&to_hstring(w_pc(k))&
                " overtaken by "&to_hstring(rp)&" (only M ops and loads complete late)" severity failure;end if;
            end loop;
            assert rr=w_rd(hit)(4 downto 0) report "destination mismatch PC="&to_hstring(rp) severity failure;
            if rr/="00000" then assert rdt=w_data(hit) report "result mismatch PC="&to_hstring(rp)&" got="&to_hstring(rdt)&" expected="&to_hstring(w_data(hit)) severity failure;end if;
            if hit>0 then reorders:=reorders+1;end if;
            for k in 0 to 62 loop
              if k>=hit then w_pc(k):=w_pc(k+1);w_insn(k):=w_insn(k+1);w_rd(k):=w_rd(k+1);w_data(k):=w_data(k+1);end if;
            end loop;
            w_count:=w_count-1;
          end if;
          retires:=retires+1;
        end if;
        if halt='1' then
          assert not SELF_CHECK report "privileged core unexpectedly halted" severity failure;
          finished:=finished+1;
          if finished=5 then
            assert fp=expected_fp and fc=expected_fc report "fault mismatch "&to_hstring(fp)&" cause="&to_hstring(fc) severity failure;
            assert endfile(expected) and w_count=0 and endfile(stores) report "missing architectural events" severity failure;
            report "CORE_PASS retires="&integer'image(retires)&" stores="&integer'image(writes)&" cycles="&integer'image(to_integer(unsigned(cy(30 downto 0))))&" stalls="&integer'image(to_integer(unsigned(st(30 downto 0))))&" mispredictions="&integer'image(to_integer(unsigned(mp(30 downto 0))))&" out_of_order="&integer'image(reorders);
            finish;
          end if;
        end if;
        assert ticks<200000 or (SELF_CHECK and ticks<2000000) report "timeout" severity failure;
      end if;
    end if;
  end process;
end architecture;
