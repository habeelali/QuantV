-- Sv32 translation subsystem: independent I/D TLBs, shared blocking
-- walker, hardware A/D updates, dynamic permissions and post-translation PMP.
-- The caller must grant walk_lock exclusive ownership of the data-cache port
-- through each entire walk, including the PTE read/modify/write sequence.
-- Flush poisons fills for all already accepted translations; their responses
-- still drain, and the caller discards canceled instruction requests.
-- TLB hits, bare/M-mode accesses and permission/PMP faults resolve in the cycle
-- a request is presented. Only misses and A/D updates enter the walker. A
-- walk's result is delivered only if the live request still matches the one
-- that started it; otherwise it only fills the TLB and the port looks up again.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_mmu is
  generic(TLB_BITS:positive:=2;PMP_ENTRIES:positive:=8;
    RAM_BASE:word_t:=x"08000000";RAM_MASK:word_t:=x"f8000000");
  port(clk,resetn,flush:in std_logic;satp:in word_t;sum,mxr:in std_logic;
    i_valid:in std_logic;i_va:in word_t;i_priv:in std_logic_vector(1 downto 0);
    i_ready:out std_logic;i_pa:out std_logic_vector(33 downto 0);i_error,i_page_fault:out std_logic;
    d_valid:in std_logic;d_va:in word_t;d_priv,d_kind:in std_logic_vector(1 downto 0);
    d_size:in std_logic_vector(2 downto 0);d_atomic:in std_logic;
    d_ready:out std_logic;d_pa:out std_logic_vector(33 downto 0);d_error,d_page_fault:out std_logic;
    pmpcfg:in pmp_cfg_array_t(0 to PMP_ENTRIES-1);pmpaddr:in pmp_addr_array_t(0 to PMP_ENTRIES-1);
    mem_valid,mem_write:out std_logic;mem_address,mem_wdata:out word_t;
    mem_ready:in std_logic;mem_rdata:in word_t;mem_error:in std_logic;
    busy,walk_lock:out std_logic;i_tlb_misses,d_tlb_misses:out word_t;
    -- The data request would resolve this cycle without a walk (TLB hit with
    -- A/D already set, bare/M-mode, or a permission fault): lets a core probe
    -- without starting a walk, which could set A/D for a speculative access.
    d_hit:out std_logic:='0');
end entity;
architecture rtl of rv32_mmu is
  constant ENTRIES:positive:=2**TLB_BITS;
  subtype physical_t is std_logic_vector(33 downto 0);
  type words_t is array(0 to 1) of word_t;
  type physicals_t is array(0 to 1) of physical_t;
  type modes_t is array(0 to 1) of std_logic_vector(1 downto 0);
  type sizes_t is array(0 to 1) of std_logic_vector(2 downto 0);
  type request_state_t is(IDLE,WAIT_WALK);
  type request_states_t is array(0 to 1) of request_state_t;
  type tlb_entry_t is record
    valid,superpage,global_mapping:std_logic;
    vpn:std_logic_vector(19 downto 0);
    asid:std_logic_vector(8 downto 0);
    pte:word_t;
  end record;
  constant EMPTY_ENTRY:tlb_entry_t:=('0','0','0',(others=>'0'),(others=>'0'),(others=>'0'));
  type tlb_bank_t is array(0 to ENTRIES-1) of tlb_entry_t;
  type tlbs_t is array(0 to 1) of tlb_bank_t;
  type indices_t is array(0 to 1) of natural range 0 to ENTRIES-1;
  type counts_t is array(0 to 1) of unsigned(31 downto 0);
  signal qstate:request_states_t:=(others=>IDLE);
  signal va,root:words_t:=(others=>(others=>'0'));
  signal priv,kind:modes_t:=(others=>"11");signal size:sizes_t:=(others=>"010");
  signal qsum,qmxr,atomic,canceled:std_logic_vector(0 to 1):=(others=>'0');
  signal candidate:physicals_t:=(others=>(others=>'0'));
  signal found,superpage,target_allowed,target_good:std_logic_vector(0 to 1):=(others=>'0');
  signal resolved,resolved_error,resolved_page:std_logic_vector(0 to 1);
  signal cur_va,cur_root:words_t;signal cur_priv,cur_kind:modes_t;signal cur_size:sizes_t;
  signal cur_sum,cur_mxr,cur_atomic:std_logic_vector(0 to 1);
  signal hit_pte:words_t:=(others=>(others=>'0'));
  signal tlb:tlbs_t:=(others=>(others=>EMPTY_ENTRY));
  signal next_slot:indices_t:=(others=>0);signal misses:counts_t:=(others=>(others=>'0'));
  type walk_state_t is(W_IDLE,W_CHECK,W_READ,W_DECODE,W_VALIDATE,W_UPDATE,W_COMPLETE);
  signal wstate:walk_state_t:=W_IDLE;
  signal owner:natural range 0 to 1:=0;
  signal level,global_mapping,walk_super,walk_error,walk_page:std_logic:='0';
  signal pte:word_t:=(others=>'0');signal walk_address,walk_pa:physical_t:=(others=>'0');
  signal walk_allowed,walk_good:std_logic;
  signal pmp_masks:pmp_addr_array_t(0 to PMP_ENTRIES-1);
  signal walk_kind:std_logic_vector(1 downto 0);
  function vpn_match(entry:tlb_entry_t;address:word_t) return boolean is
  begin
    if entry.superpage='1' then return entry.vpn(19 downto 10)=address(31 downto 22);
    else return entry.vpn=address(31 downto 12);end if;
  end;
  function translate(address,pte:word_t;large:std_logic) return physical_t is
  begin
    if large='1' then return pte(31 downto 20)&address(21 downto 0);
    else return pte(31 downto 10)&address(11 downto 0);end if;
  end;
  function permission(pte:word_t;privilege,access_kind:std_logic_vector(1 downto 0);s,m:std_logic) return boolean is
    variable ok:boolean;
  begin
    if privilege="00" and pte(4)='0' then return false;end if;
    if privilege="01" and pte(4)='1' then
      if access_kind="00" or s='0' then return false;end if;
    end if;
    case access_kind is
      when "00" => ok:=pte(3)='1';
      when "01" => ok:=pte(1)='1' or (m='1' and pte(3)='1');
      when "10" => ok:=pte(2)='1';
      when "11" => ok:=pte(1)='1' and pte(2)='1';
      when others => ok:=false;
    end case;
    return ok;
  end;
begin
  assert TLB_BITS<=5 report "TLB configuration too large for this target" severity failure;
  -- A waiting port takes its result directly from the walker's final cycle.
  i_ready<=(flag(qstate(0)=IDLE) and i_valid and resolved(0)) or (i_valid and
    flag(qstate(0)=WAIT_WALK and wstate=W_COMPLETE and owner=0 and i_va=va(0) and i_priv=priv(0)));
  d_ready<=(flag(qstate(1)=IDLE) and d_valid and resolved(1)) or (d_valid and
    flag(qstate(1)=WAIT_WALK and wstate=W_COMPLETE and owner=1 and d_va=va(1) and d_priv=priv(1) and d_kind=kind(1)));
  i_pa<=candidate(0);d_pa<=candidate(1);
  d_hit<=flag(qstate(1)=IDLE) and resolved(1);
  i_error<=resolved_error(0) when qstate(0)=IDLE else walk_error;
  d_error<=resolved_error(1) when qstate(1)=IDLE else walk_error;
  i_page_fault<=resolved_page(0) when qstate(0)=IDLE else walk_page;
  d_page_fault<=resolved_page(1) when qstate(1)=IDLE else walk_page;
  -- An idle port looks up its live request; a waiting port uses its capture.
  cur_va(0)<=i_va when qstate(0)=IDLE else va(0);cur_va(1)<=d_va when qstate(1)=IDLE else va(1);
  cur_priv(0)<=i_priv when qstate(0)=IDLE else priv(0);cur_priv(1)<=d_priv when qstate(1)=IDLE else priv(1);
  cur_kind(0)<="00" when qstate(0)=IDLE else kind(0);cur_kind(1)<=d_kind when qstate(1)=IDLE else kind(1);
  cur_size(0)<="010" when qstate(0)=IDLE else size(0);cur_size(1)<=d_size when qstate(1)=IDLE else size(1);
  cur_atomic(0)<='0' when qstate(0)=IDLE else atomic(0);cur_atomic(1)<=d_atomic when qstate(1)=IDLE else atomic(1);
  cur_root(0)<=satp when qstate(0)=IDLE else root(0);cur_root(1)<=satp when qstate(1)=IDLE else root(1);
  cur_sum(0)<=sum when qstate(0)=IDLE else qsum(0);cur_sum(1)<=sum when qstate(1)=IDLE else qsum(1);
  cur_mxr(0)<=mxr when qstate(0)=IDLE else qmxr(0);cur_mxr(1)<=mxr when qstate(1)=IDLE else qmxr(1);
  i_tlb_misses<=std_logic_vector(misses(0));d_tlb_misses<=std_logic_vector(misses(1));
  busy<=flag(qstate(0)/=IDLE or qstate(1)/=IDLE or wstate/=W_IDLE);
  walk_lock<=flag(wstate/=W_IDLE);
  process(all)
    variable hit:boolean;
  begin
    for k in 0 to 1 loop
      hit:=false;found(k)<='0';hit_pte(k)<=(others=>'0');superpage(k)<='0';
      for n in 0 to ENTRIES-1 loop
        -- No request is presented while flush is high (the core holds fetch and
        -- data translation while a SYSTEM instruction is in MEM/WB), and flush
        -- empties the TLB at that edge, so hits need not be masked here.
        if not hit and tlb(k)(n).valid='1' and vpn_match(tlb(k)(n),cur_va(k)) and
          (tlb(k)(n).global_mapping='1' or tlb(k)(n).asid=cur_root(k)(30 downto 22)) then
          found(k)<='1';hit_pte(k)<=tlb(k)(n).pte;superpage(k)<=tlb(k)(n).superpage;hit:=true;
        end if;
      end loop;
    end loop;
  end process;
  ports:for k in 0 to 1 generate
    candidate(k)<=walk_pa when qstate(k)=WAIT_WALK and owner=k and (wstate=W_VALIDATE or wstate=W_UPDATE or wstate=W_COMPLETE) else
      translate(cur_va(k),hit_pte(k),superpage(k)) when cur_root(k)(31)='1' and cur_priv(k)/="11" and found(k)='1' else "00"&cur_va(k);
    -- Requests are naturally aligned and at most 4 bytes (misaligned ones
    -- trap in the core first), so the word-granular checker is exact.
    pmp:entity work.rv32_pmp_word generic map(ENTRIES=>PMP_ENTRIES)
      port map(address=>candidate(k),access_kind=>cur_kind(k),privilege=>cur_priv(k),cfg=>pmpcfg,pmpaddr=>pmpaddr,masks=>pmp_masks,allowed=>target_allowed(k));
    target_good(k)<=target_allowed(k) and flag(candidate(k)(33 downto 32)="00" and
      (cur_atomic(k)='0' or (candidate(k)(31 downto 0) and RAM_MASK)=(RAM_BASE and RAM_MASK)));
    process(all) begin
      -- Whether a request resolves now never depends on PMP: a hit needing an
      -- A/D update walks, and the walker reports any PMP access fault itself.
      resolved(k)<='1';resolved_error(k)<='0';resolved_page(k)<='0';
      if cur_root(k)(31)='0' or cur_priv(k)="11" then
        resolved_error(k)<=not target_good(k);
      elsif found(k)='1' and permission(hit_pte(k),cur_priv(k),cur_kind(k),cur_sum(k),cur_mxr(k))=false then
        resolved_error(k)<='1';resolved_page(k)<='1';
      elsif found(k)='1' and hit_pte(k)(6)='1' and
        ((cur_kind(k)/="10" and cur_kind(k)/="11") or hit_pte(k)(7)='1') then
        resolved_error(k)<=not target_good(k);
      else
        resolved(k)<='0';
      end if;
    end process;
  end generate;
  -- PTE addresses are PMP/PMA-checked in the state before their access, so
  -- walker memory requests come straight from registers.
  walk_kind<="10" when wstate=W_VALIDATE or wstate=W_UPDATE else "01";
  masks:entity work.rv32_pmp_masks generic map(ENTRIES=>PMP_ENTRIES) port map(pmpcfg,pmpaddr,pmp_masks);
  pmp_walk:entity work.rv32_pmp_word generic map(ENTRIES=>PMP_ENTRIES)
    port map(address=>walk_address,access_kind=>walk_kind,privilege=>"01",cfg=>pmpcfg,pmpaddr=>pmpaddr,masks=>pmp_masks,allowed=>walk_allowed);
  walk_good<=walk_allowed and flag(walk_address(33 downto 32)="00" and
    (walk_address(31 downto 0) and RAM_MASK)=(RAM_BASE and RAM_MASK));
  mem_valid<=flag(wstate=W_READ or wstate=W_UPDATE);
  mem_write<=flag(wstate=W_UPDATE);mem_address<=walk_address(31 downto 0);mem_wdata<=pte;
  process(clk)
    variable selected:natural range 0 to 1;
    variable updated:word_t;
    variable large,writing:boolean;
  begin
    if rising_edge(clk) then
      if resetn='0' then
        qstate<=(others=>IDLE);tlb<=(others=>(others=>EMPTY_ENTRY));next_slot<=(others=>0);
        wstate<=W_IDLE;misses<=(others=>(others=>'0'));canceled<=(others=>'0');
      else
        for k in 0 to 1 loop
          case qstate(k) is
            when IDLE =>
              if ((k=0 and i_valid='1') or (k=1 and d_valid='1')) and resolved(k)='0' then
                va(k)<=cur_va(k);priv(k)<=cur_priv(k);kind(k)<=cur_kind(k);size(k)<=cur_size(k);atomic(k)<=cur_atomic(k);
                root(k)<=satp;qsum(k)<=sum;qmxr(k)<=mxr;canceled(k)<=flush;
                misses(k)<=misses(k)+1;qstate(k)<=WAIT_WALK;
              end if;
            when WAIT_WALK =>
              if wstate=W_COMPLETE and owner=k then
                qstate(k)<=IDLE;
                if walk_error='0' and canceled(k)='0' and flush='0' then
                  for n in 0 to ENTRIES-1 loop
                    if tlb(k)(n).valid='1' and vpn_match(tlb(k)(n),va(k)) and
                      (tlb(k)(n).asid=root(k)(30 downto 22) or tlb(k)(n).global_mapping='1' or global_mapping='1') then
                      tlb(k)(n).valid<='0';
                    end if;
                  end loop;
                  tlb(k)(next_slot(k))<=('1',walk_super,global_mapping,va(k)(31 downto 12),root(k)(30 downto 22),pte);
                  if next_slot(k)=ENTRIES-1 then next_slot(k)<=0;else next_slot(k)<=next_slot(k)+1;end if;
                end if;
              end if;
          end case;
          if flush='1' then
            for n in 0 to ENTRIES-1 loop tlb(k)(n).valid<='0';end loop;
            if qstate(k)/=IDLE then canceled(k)<='1';end if;
          end if;
        end loop;
        case wstate is
          when W_IDLE =>
            if qstate(1)=WAIT_WALK or qstate(0)=WAIT_WALK then
              if qstate(1)=WAIT_WALK then selected:=1;else selected:=0;end if;
              owner<=selected;level<='1';global_mapping<='0';walk_error<='0';walk_page<='0';walk_super<='0';
              walk_address<=root(selected)(21 downto 0)&va(selected)(31 downto 22)&"00";wstate<=W_CHECK;
            end if;
          when W_CHECK =>
            if walk_good='0' then walk_error<='1';walk_page<='0';wstate<=W_COMPLETE;
            else wstate<=W_READ;end if;
          when W_READ =>
            if mem_ready='1' then
              if mem_error='1' then walk_error<='1';walk_page<='0';wstate<=W_COMPLETE;
              else pte<=mem_rdata;wstate<=W_DECODE;end if;
            end if;
          when W_DECODE =>
            if pte(0)='0' or (pte(1)='0' and pte(2)='1') then
              walk_error<='1';walk_page<='1';wstate<=W_COMPLETE;
            elsif pte(1)='1' or pte(3)='1' then
              large:=level='1';walk_super<=level;
              walk_pa<=translate(va(owner),pte,level);global_mapping<=global_mapping or pte(5);
              if (large and pte(19 downto 10)/="0000000000") or not permission(pte,priv(owner),kind(owner),qsum(owner),qmxr(owner)) then
                walk_error<='1';walk_page<='1';wstate<=W_COMPLETE;
              else wstate<=W_VALIDATE;end if;
            elsif level='0' or pte(4)='1' or pte(6)='1' or pte(7)='1' then
              walk_error<='1';walk_page<='1';wstate<=W_COMPLETE;
            else
              global_mapping<=global_mapping or pte(5);level<='0';
              walk_address<=pte(31 downto 10)&va(owner)(21 downto 12)&"00";wstate<=W_CHECK;
            end if;
          when W_VALIDATE =>
            writing:=kind(owner)="10" or kind(owner)="11";
            if target_good(owner)='0' then walk_error<='1';walk_page<='0';wstate<=W_COMPLETE;
            elsif pte(6)='0' or (writing and pte(7)='0') then
              if walk_good='0' then walk_error<='1';walk_page<='0';wstate<=W_COMPLETE;
              else
                updated:=pte;updated(6):='1';if writing then updated(7):='1';end if;
                pte<=updated;wstate<=W_UPDATE;
              end if;
            else wstate<=W_COMPLETE;end if;
          when W_UPDATE =>
            if mem_ready='1' then walk_error<=mem_error;walk_page<='0';wstate<=W_COMPLETE;end if;
          when W_COMPLETE => wstate<=W_IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
