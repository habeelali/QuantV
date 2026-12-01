-- Out-of-order RV32IMA core (M/S/U, Sv32, PMP).
-- Front end: predicted fetch into a 3-entry queue.
-- Back end:
--   Rename/dispatch: one instruction per cycle; a map table names, for each
--   architectural register, the reorder-buffer entry that will write it
--   (ROB-based renaming). Operands come from the architectural file, a
--   finished ROB entry, or a result bus in the same cycle.
--   Issue queue (IQ_N entries, data capture): ALU/branch/jump/LUI/AUIPC and M
--   ops wait for their operands, woken by three result buses (ALU, M unit,
--   load/store unit); the oldest ready op issues to the ALU each cycle and the
--   oldest ready M op to the multiply/divide unit. A dependent ALU op issues
--   in the cycle its producer executes (bypass), so chains run back to back.
--   Load queue and store queue (2 entries each, program order within each).
--   A store to RAM leaves the store queue as soon as its operands are ready:
--   it is translated (before it reaches the ROB head only on a TLB hit, so no
--   walk sets A/D for a store that may be discarded), checked, and moved to
--   the store buffer, and its ROB entry is done. The store buffer (SB_N
--   entries, program order) holds stores until they commit and then writes
--   them to the data port in the background, in cycles the load/store unit
--   does not use it; a flush drops the uncommitted ones. Stores outside RAM,
--   AMOs/LR/SC and FENCE run at the ROB head with the store buffer empty, as
--   do SYSTEM instructions and FENCE.I.
--   A load runs as soon as its base is known and every older store-queue and
--   store-buffer entry has a known address whose word within the page differs
--   (virtual aliases share the page offset, so this rules out overlap); FENCE
--   blocks younger loads until it commits. Loads to RAM (LOAD_OOO_BASE/MASK)
--   run speculatively; loads elsewhere wait for the head and an empty store
--   buffer.
--   Reorder buffer (8 entries): results are written to the architectural
--   registers in program order, one per cycle. Exceptions and interrupts are
--   taken only here, so they are precise. A branch whose target was
--   mispredicted redirects fetch when it executes and stops dispatch; when it
--   commits, everything younger is discarded. SYSTEM instructions (CSRs,
--   ECALL/EBREAK, xRET, WFI, SFENCE.VMA) and FENCE.I dispatch alone, execute at
--   the head and restart fetch after themselves.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;

entity rv32_ooo_core is
  generic(RESET_PC : std_logic_vector(31 downto 0) := x"00010000";
          PREDICT_ENABLE:boolean:=true;BP_INDEX_BITS:positive:=6;ENABLE_M:boolean:=true;
          PRIVILEGED_ENABLE:boolean:=false;ENABLE_A:boolean:=true;MMU_ENABLE:boolean:=false;
          ATOMIC_BASE:std_logic_vector(31 downto 0):=x"08000000";
          ATOMIC_MASK:std_logic_vector(31 downto 0):=x"f8000000";
          TLB_BITS:positive:=2;
          LOAD_OOO_BASE:std_logic_vector(31 downto 0):=x"08000000";
          LOAD_OOO_MASK:std_logic_vector(31 downto 0):=x"f8000000");
  port(
    clk,resetn : in std_logic;
    i_valid : out std_logic; i_addr : out std_logic_vector(31 downto 0);
    i_ready : in std_logic; i_rdata : in std_logic_vector(31 downto 0); i_error : in std_logic;
    d_valid,d_write : out std_logic; d_addr,d_wdata : out std_logic_vector(31 downto 0);
    d_wstrb : out std_logic_vector(3 downto 0);
    d_ready : in std_logic; d_rdata : in std_logic_vector(31 downto 0); d_error : in std_logic;
    halted : out std_logic; fault_pc,fault_cause : out std_logic_vector(31 downto 0);
    retire_valid : out std_logic; retire_pc,retire_insn,retire_data : out std_logic_vector(31 downto 0);
    retire_rd : out std_logic_vector(4 downto 0);
    cycles,instret,stall_cycles,mispredictions : out std_logic_vector(63 downto 0);
    icache_invalidate:out std_logic;
    irq_msip,irq_mtip,irq_meip,irq_seip:in std_logic:='0';
    time_value:in std_logic_vector(63 downto 0):=(others=>'0');
    event_imiss,event_dmiss:in std_logic:='0';
    tlb_invalidate:out std_logic:='0';
    i_hint,d_hint:out std_logic_vector(31 downto 0);
    dstore_empty:in std_logic:='1'
  );
  attribute X_INTERFACE_INFO : string;
  attribute X_INTERFACE_PARAMETER : string;
  attribute X_INTERFACE_INFO of clk : signal is "xilinx.com:signal:clock:1.0 clk CLK";
  attribute X_INTERFACE_PARAMETER of clk : signal is "ASSOCIATED_RESET resetn";
  attribute X_INTERFACE_INFO of resetn : signal is "xilinx.com:signal:reset:1.0 resetn RST";
  attribute X_INTERFACE_PARAMETER of resetn : signal is "POLARITY ACTIVE_LOW";
end entity;

architecture rtl of rv32_ooo_core is
  constant TRANSLATION_ENABLED:boolean:=MMU_ENABLE and PRIVILEGED_ENABLE;
  constant ROB_N:positive:=8;
  constant IQ_N:positive:=4;
  constant LQ_N:positive:=2; -- load queue and store queue entries
  subtype tag_t is unsigned(2 downto 0);
  subtype lqi_t is unsigned(0 downto 0);
  type words_t is array(natural range <>) of word_t;
  type tags_t is array(natural range <>) of tag_t;
  type r5_t is array(natural range <>) of std_logic_vector(4 downto 0);
  type f3s_t is array(natural range <>) of std_logic_vector(2 downto 0);

  -- Architectural registers (one write port at commit, two read ports).
  type regfile_t is array(0 to 31) of word_t;
  signal regs:regfile_t:=(others=>(others=>'0'));
  attribute ram_style:string;
  attribute ram_style of regs:signal is "distributed";
  signal ra1,ra2:std_logic_vector(4 downto 0);
  signal rv1,rv2:word_t;

  -- Front end.
  signal next_fetch,fetch_addr:word_t:=RESET_PC;
  signal fetch_pred_next,predicted_target:word_t:=RESET_PC;
  signal predicted_taken,train_valid:std_logic;
  signal fetch_busy,fetch_drop:std_logic:='0';
  signal fetch_pa:word_t:=(others=>'0');
  signal fetch_xerr,fetch_xpage,fetch_want:std_logic:='0';
  constant FQ_DEPTH:positive:=3;
  type fq_words_t is array(0 to FQ_DEPTH-1) of word_t;
  signal fq_pc,fq_insn,fq_pred:fq_words_t:=(others=>(others=>'0'));
  signal fq_err,fq_pf:std_logic_vector(0 to FQ_DEPTH-1):=(others=>'0');
  signal fq_head:natural range 0 to FQ_DEPTH-1:=0;
  signal fq_count:natural range 0 to FQ_DEPTH:=0;
  signal fetch_done,fetch_issue,fq_push,fq_pop,front_flush:std_logic;
  signal fd_v,fd_err,fd_pf:std_logic;
  signal fd_pc,fd_insn,fd_pred:word_t;
  signal fetch_error,fetch_page_fault,i_complete,fetch_permission,instruction_allowed,pma_i_error:std_logic:='1';
  signal frontend_target:word_t;

  -- Decode of the instruction at the head of the fetch queue.
  type dec_t is record
    uses1,uses2,wr,bad:std_logic;
    alu,branch,jal,jalr,lui,auipc,m,load,store,amo,sys,fence_i,fence:std_logic;
    useimm,sub:std_logic;
    aluop:std_logic_vector(2 downto 0);
    imm:word_t;
  end record;
  signal dec:dec_t;

  -- Map table: pending producer (ROB tag) per architectural register.
  signal map_valid:std_logic_vector(0 to 31):=(others=>'0');
  signal map_tag:tags_t(0 to 31):=(others=>(others=>'0'));

  -- Reorder buffer.
  signal rob_valid,rob_done,rob_exc,rob_wr,rob_store,rob_lsu,rob_sys,rob_fencei,rob_squash:
    std_logic_vector(0 to ROB_N-1):=(others=>'0');
  -- A faulting entry keeps its trap value (tval) in the result field.
  signal rob_pc,rob_insn,rob_result:words_t(0 to ROB_N-1):=(others=>(others=>'0'));
  signal rob_cause:r5_t(0 to ROB_N-1):=(others=>(others=>'0'));
  signal rob_rd:r5_t(0 to ROB_N-1):=(others=>(others=>'0'));
  signal rob_head,rob_tail:tag_t:=(others=>'0');
  signal rob_count:natural range 0 to ROB_N:=0;

  -- Issue queue.
  signal iq_v,iq_s1r,iq_s2r,iq_m,iq_alu,iq_branch,iq_jal,iq_jalr,iq_lui,iq_auipc,iq_useimm,iq_sub:
    std_logic_vector(0 to IQ_N-1):=(others=>'0');
  signal iq_tag,iq_s1t,iq_s2t:tags_t(0 to IQ_N-1):=(others=>(others=>'0'));
  signal iq_s1v,iq_s2v,iq_imm,iq_pc,iq_pred:words_t(0 to IQ_N-1):=(others=>(others=>'0'));
  signal iq_op:f3s_t(0 to IQ_N-1):=(others=>(others=>'0'));
  signal iq_f3:f3s_t(0 to IQ_N-1):=(others=>(others=>'0'));

  -- Load queue (loads, program order).
  signal lq_v,lq_s1r:std_logic_vector(0 to LQ_N-1):=(others=>'0');
  signal lq_tag,lq_s1t:tags_t(0 to LQ_N-1):=(others=>(others=>'0'));
  signal lq_s1v,lq_imm:words_t(0 to LQ_N-1):=(others=>(others=>'0'));
  signal lq_f3:f3s_t(0 to LQ_N-1):=(others=>(others=>'0'));
  signal lq_head,lq_tail:lqi_t:=(others=>'0');
  signal lq_count:natural range 0 to LQ_N:=0;
  -- Store queue (stores, AMOs/LR/SC, FENCE; program order; run at the head).
  signal sq_v,sq_amo,sq_fence,sq_s1r,sq_s2r:std_logic_vector(0 to LQ_N-1):=(others=>'0');
  signal sq_tag,sq_s1t,sq_s2t:tags_t(0 to LQ_N-1):=(others=>(others=>'0'));
  signal sq_s1v,sq_s2v,sq_imm:words_t(0 to LQ_N-1):=(others=>(others=>'0'));
  signal sq_f3:f3s_t(0 to LQ_N-1):=(others=>(others=>'0'));
  signal sq_aop:r5_t(0 to LQ_N-1):=(others=>(others=>'0'));
  signal sq_head,sq_tail:lqi_t:=(others=>'0');
  signal sq_count:natural range 0 to LQ_N:=0;
  -- A store that cannot go early (TLB miss, or not RAM) waits for the head.
  signal sq_late:std_logic_vector(0 to LQ_N-1):=(others=>'0');
  -- Store buffer: translated stores, committed (sb_c) or not, program order.
  constant SB_N:positive:=4;
  subtype sbi_t is unsigned(1 downto 0);
  type strbs_t is array(natural range <>) of std_logic_vector(3 downto 0);
  signal sb_v,sb_c:std_logic_vector(0 to SB_N-1):=(others=>'0');
  signal sb_tag:tags_t(0 to SB_N-1):=(others=>(others=>'0'));
  signal sb_pa,sb_wd:words_t(0 to SB_N-1):=(others=>(others=>'0'));
  signal sb_ws:strbs_t(0 to SB_N-1):=(others=>(others=>'0'));
  signal sb_head,sb_tail,sb_cptr:sbi_t:=(others=>'0');
  signal sb_hold:std_logic:='0';
  signal sb_empty,sb_space,sb_want,sb_port,sb_accept,lsu_ready:std_logic;
  signal md_hit,lsu_probe_miss,st_head_go,st_early_go,st_plain:std_logic;
  signal lsu_ram_r:std_logic:='0';

  -- Result buses: 0 ALU, 1 multiply/divide, 2 load/store unit.
  signal c0_v,c1_v,c2_v:std_logic;
  signal c0_t,c1_t,c2_t:tag_t;
  signal c0_d,c1_d,c2_d:word_t;
  signal lsu_answer:std_logic;signal lsu_answer_d:word_t;
  signal c2r_v:std_logic:='0';signal c2r_t:tag_t:=(others=>'0');signal c2r_d:word_t:=(others=>'0');

  -- ALU execute stage.
  signal ex_v,ex_branch,ex_jal,ex_jalr,ex_lui,ex_auipc,ex_useimm,ex_sub:std_logic:='0';
  signal ex_tag:tag_t:=(others=>'0');
  signal ex_a,ex_b,ex_imm,ex_pc,ex_pred:word_t:=(others=>'0');
  signal ex_op,ex_f3:std_logic_vector(2 downto 0):=(others=>'0');
  signal alu_b,alu_y,ex_result,ex_target,ex_next:word_t;
  signal ex_taken,ex_mis,ex_misalign,ex_redirect:std_logic;

  -- Issue selection.
  signal sel_alu,sel_m:natural range 0 to IQ_N-1;
  signal have_alu,have_m:std_logic;
  signal issue_a,issue_b:word_t;
  signal iq_ready:std_logic_vector(0 to IQ_N-1);

  -- Multiply/divide unit.
  signal m_busy,m_discard:std_logic:='0';
  signal m_tag:tag_t:=(others=>'0');
  signal m_valid:std_logic:='0';signal m_ready:std_logic;
  signal m_a,m_b:word_t:=(others=>'0');signal m_result:word_t;
  signal m_op:std_logic_vector(2 downto 0):=(others=>'0');

  -- Load/store unit.
  type lsu_state_t is(L_IDLE,L_XLATE,L_READY,L_MEM,L_AMO,L_DRAIN,L_FAULT);
  signal lsu_state:lsu_state_t:=L_IDLE;
  signal lsu_tag:tag_t:=(others=>'0');
  signal lsu_va,lsu_pa,lsu_data:word_t:=(others=>'0');
  signal lsu_f3:std_logic_vector(2 downto 0):=(others=>'0');
  signal lsu_aop:std_logic_vector(4 downto 0):=(others=>'0');
  signal lsu_load,lsu_store,lsu_amo:std_logic:='0';
  signal lsu_value:word_t;
  signal lsu_from_sq:std_logic:='0';
  signal ld_base,st_base,st_operand:word_t;
  signal ld_base_ready,st_base_ready,st_operand_ready,st_at_head,ld_at_head,ld_clear,ld_go,st_go:std_logic;
  signal ld_addr,st_addr:word_t;signal ld_mis,st_mis:std_logic;
  signal pmp_address:word_t;
  signal lsu_kind:std_logic_vector(1 downto 0);
  signal lsu_ram:std_logic;
  signal lsu_mis,lsu_fault_page:std_logic:='0';

  -- Memory port: load/store unit or atomic unit; walker through the mux.
  signal cpu_d_valid,cpu_d_write:std_logic;
  signal cpu_d_address,cpu_d_data:word_t;
  signal cpu_d_strobe:std_logic_vector(3 downto 0);
  signal data_ready,data_error:std_logic;
  signal data_read_value:word_t;
  signal atomic_valid,atomic_ready,atomic_error,atomic_mem_valid,atomic_mem_write,atomic_invalidate:std_logic;
  signal atomic_result,atomic_address,atomic_wdata:word_t;
  signal atomic_pma_fault,data_pmp_fault,data_allowed:std_logic;
  signal data_privilege:std_logic_vector(1 downto 0);

  -- MMU.
  signal mi_valid,mi_ready,mi_error,mi_page,md_valid,md_ready,md_error,md_page:std_logic;
  signal mi_address,md_address:std_logic_vector(33 downto 0);
  signal mmu_busy,walker_lock,pt_valid,pt_write,pt_ready,pt_error,mmu_flush:std_logic;
  signal pt_address,pt_data,pt_read,tlb_imiss,tlb_dmiss:word_t;
  signal mmu_d_kind:std_logic_vector(1 downto 0);

  -- CSR / commit.
  signal csr_valid,csr_commit,csr_write,csr_bad,csr_mret,csr_sret,csr_return_bad,csr_redirect:std_logic;
  signal csr_address:std_logic_vector(11 downto 0);signal csr_op:std_logic_vector(1 downto 0);
  signal csr_source,csr_read,csr_redirect_pc,csr_status,csr_satp:word_t;
  signal csr_priv:std_logic_vector(1 downto 0);
  signal csr_irq,csr_wake,trap_event,irq_take:std_logic;
  signal csr_irq_cause,trap_cause,trap_pc,trap_tval:word_t;
  signal pmpcfg:pmp_cfg_array_t(0 to 7);
  signal pmpaddr:pmp_addr_array_t(0 to 7);
  signal hpm_now:std_logic_vector(3 downto 0);
  signal hpm_events:std_logic_vector(3 downto 0):=(others=>'0');
  signal stopped:std_logic:='0';
  signal cycle_count,retire_count,stall_count,mispredict_count:unsigned(63 downto 0):=(others=>'0');

  -- Commit decisions for the ROB head.
  signal head_valid,head_ready,commit,head_sys,head_exc_now:std_logic;
  signal head_cause,head_tval:word_t;
  signal sys_exec,sys_trap,sys_redirect,flush,flush_redirect,head_store_busy:std_logic;
  signal sys_cause:word_t;
  signal sys_result:word_t;
  signal sys_wb:std_logic;
  signal redirect_pc:word_t;
  signal squash_pending:std_logic:='0';
  signal squash_tag:tag_t:=(others=>'0');
  signal ser_pending:std_logic:='0';
  signal fencei_wait:std_logic;
  signal sfence_now,satp_write_now:std_logic;

  -- Dispatch.
  signal dispatch,disp_serial,disp_needs_iq,disp_needs_lq,disp_needs_sq,iq_free_ok:std_logic;
  signal iq_free:natural range 0 to IQ_N-1;
  signal s1_ready,s2_ready:std_logic;
  signal s1_val,s2_val:word_t;
  signal s1_tag,s2_tag:tag_t;

  function age(t,head:tag_t) return unsigned is
  begin return t-head;end;
  function hit(t:tag_t;v0:std_logic;t0:tag_t;v1:std_logic;t1:tag_t;v2:std_logic;t2:tag_t) return boolean is
  begin return (v0='1' and t=t0) or (v1='1' and t=t1) or (v2='1' and t=t2);end;
  -- Store data and byte strobes on the 32-bit port.
  function st_wdata(d:word_t;a:std_logic_vector(1 downto 0)) return word_t is
  begin return std_logic_vector(shift_left(unsigned(d),8*to_integer(unsigned(a))));end;
  function st_wstrb(f3:std_logic_vector(2 downto 0);a:std_logic_vector(1 downto 0)) return std_logic_vector is
  begin
    case f3(1 downto 0) is
      when "00" => return std_logic_vector(shift_left(to_unsigned(1,4),to_integer(unsigned(a))));
      when "01" => return std_logic_vector(shift_left(to_unsigned(3,4),to_integer(unsigned(a))));
      when others => return "1111";
    end case;
  end;
begin
  ---------------------------------------------------------------------------
  -- Fetch.
  ---------------------------------------------------------------------------
  no_translation:if not TRANSLATION_ENABLED generate
    i_addr<=fetch_addr;i_valid<=fetch_busy and fetch_permission;
    i_complete<=i_ready or (fetch_busy and not fetch_permission);
    fetch_error<=i_error or not fetch_permission;fetch_page_fault<='0';
    d_valid<=cpu_d_valid;d_write<=cpu_d_write;d_addr<=cpu_d_address;d_wdata<=cpu_d_data;d_wstrb<=cpu_d_strobe;
    data_ready<=d_ready;data_read_value<=d_rdata;data_error<=d_error;
    mmu_busy<='0';pt_valid<='0';pt_ready<='0';pt_write<='0';walker_lock<='0';
    mi_ready<='0';mi_error<='0';mi_page<='0';mi_address<=(others=>'0');pma_i_error<='0';
    md_ready<='0';md_error<='0';md_page<='0';md_address<=(others=>'0');md_hit<='1';
  end generate;
  translation:if TRANSLATION_ENABLED generate
    mi_valid<=fetch_want;
    mmu:entity work.rv32_mmu generic map(TLB_BITS=>TLB_BITS,RAM_BASE=>ATOMIC_BASE,RAM_MASK=>ATOMIC_MASK)
      port map(clk,resetn,mmu_flush,csr_satp,csr_status(18),csr_status(19),
        mi_valid,next_fetch,csr_priv,mi_ready,mi_address,mi_error,mi_page,
        md_valid,lsu_va,data_privilege,mmu_d_kind,'0'&lsu_f3(1 downto 0),lsu_amo,
        md_ready,md_address,md_error,md_page,pmpcfg,pmpaddr,
        pt_valid,pt_write,pt_address,pt_data,pt_ready,pt_read,pt_error,mmu_busy,walker_lock,tlb_imiss,tlb_dmiss,md_hit);
    pma_i_error<=flag(not((mi_address(31 downto 0) and ATOMIC_MASK)=(ATOMIC_BASE and ATOMIC_MASK) or
      (mi_address(31 downto 0) and x"ffffc000")=x"00010000"));
    i_addr<=fetch_pa;
    i_valid<=fetch_busy and not fetch_xerr;
    i_complete<=fetch_busy and (fetch_xerr or i_ready);
    fetch_error<=fetch_xerr or i_error;
    fetch_page_fault<=fetch_xpage and fetch_xerr;
    mux:entity work.rv32_mem_mux2 port map(clk,resetn,
      atomic_valid,cpu_d_valid,cpu_d_write,cpu_d_address,cpu_d_data,cpu_d_strobe,data_ready,data_read_value,data_error,
      walker_lock,pt_valid,pt_write,pt_address,pt_data,"1111",pt_ready,pt_read,pt_error,
      d_valid,d_write,d_addr,d_wdata,d_wstrb,d_ready,d_rdata,d_error);
  end generate;
  pmp_i:entity work.rv32_pmp port map(address=>"00"&next_fetch,size=>"010",access_kind=>"00",
    privilege=>csr_priv,cfg=>pmpcfg,pmpaddr=>pmpaddr,allowed=>instruction_allowed);
  predictor:entity work.rv32_predictor generic map(ENABLE=>PREDICT_ENABLE,INDEX_BITS=>BP_INDEX_BITS)
    port map(clk=>clk,resetn=>resetn,invalidate=>flush_redirect,lookup_pc=>next_fetch,
      predicted_taken=>predicted_taken,predicted_target=>predicted_target,
      train_valid=>train_valid,train_pc=>ex_pc,train_target=>ex_target,
      train_taken=>(ex_taken or ex_jal or ex_jalr),train_conditional=>ex_branch);
  -- Cache hints: physical bit 12 predicted from the last fetch translation.
  i_hint<=next_fetch(31 downto 13)&fetch_pa(12)&next_fetch(11 downto 0)
    when TRANSLATION_ENABLED and next_fetch(31 downto 12)=fetch_addr(31 downto 12) else next_fetch;
  d_hint<=lsu_pa;
  fd_v<=flag(fq_count/=0);fd_pc<=fq_pc(fq_head);fd_insn<=fq_insn(fq_head);
  fd_err<=fq_err(fq_head);fd_pf<=fq_pf(fq_head);fd_pred<=fq_pred(fq_head);
  fetch_done<=fetch_busy and i_complete;
  fq_push<=fetch_done and not fetch_drop and not stopped;
  -- No fetch while a SYSTEM instruction waits for its context change.
  fetch_want<=flag(fq_count<=FQ_DEPTH-2) and not stopped and not ser_pending;
  fetch_issue<=fetch_want and (not fetch_busy or fetch_done) and (mi_ready or flag(not TRANSLATION_ENABLED));
  fq_pop<=dispatch;
  front_flush<=ex_redirect or flush_redirect;
  frontend_target<=redirect_pc when flush_redirect='1' else ex_next;

  ---------------------------------------------------------------------------
  -- Decode.
  ---------------------------------------------------------------------------
  process(all)
    variable d:dec_t;variable f3:std_logic_vector(2 downto 0);variable f7:std_logic_vector(6 downto 0);
    variable insn:word_t;
  begin
    insn:=fd_insn;f3:=insn(14 downto 12);f7:=insn(31 downto 25);
    d:=(uses1=>'0',uses2=>'0',wr=>'0',bad=>'0',alu=>'0',branch=>'0',jal=>'0',jalr=>'0',lui=>'0',auipc=>'0',
        m=>'0',load=>'0',store=>'0',amo=>'0',sys=>'0',fence_i=>'0',fence=>'0',useimm=>'0',sub=>'0',
        aluop=>f3,imm=>sext(insn(31 downto 20)));
    case insn(6 downto 0) is
      when "0110111" => d.wr:='1';d.lui:='1';d.imm:=insn(31 downto 12)&x"000";
      when "0010111" => d.wr:='1';d.auipc:='1';d.imm:=insn(31 downto 12)&x"000";
      when "0010011" =>
        d.uses1:='1';d.wr:='1';d.alu:='1';d.useimm:='1';
        if f3="001" and f7/="0000000" then d.bad:='1';end if;
        if f3="101" then
          d.sub:=insn(30);
          if f7/="0000000" and f7/="0100000" then d.bad:='1';end if;
        end if;
      when "0110011" =>
        d.uses1:='1';d.uses2:='1';d.wr:='1';
        if f7="0000001" then
          if ENABLE_M then d.m:='1';else d.bad:='1';end if;
        else
          d.alu:='1';
          if f3="000" or f3="101" then
            d.sub:=insn(30);
            if f7/="0000000" and f7/="0100000" then d.bad:='1';end if;
          elsif f7/="0000000" then d.bad:='1';end if;
        end if;
      when "0000011" =>
        d.uses1:='1';d.wr:='1';d.load:='1';
        if not(f3="000" or f3="001" or f3="010" or f3="100" or f3="101") then d.bad:='1';end if;
      when "0100011" =>
        d.uses1:='1';d.uses2:='1';d.store:='1';d.imm:=sext(insn(31 downto 25)&insn(11 downto 7));
        if unsigned(f3)>2 then d.bad:='1';end if;
      when "0101111" =>
        d.uses1:='1';d.uses2:='1';d.wr:='1';d.amo:='1';d.imm:=(others=>'0');
        if insn(31 downto 27)="00010" then d.uses2:='0';end if;
        if not ENABLE_A or f3/="010" then d.bad:='1';
        elsif insn(31 downto 27)="00010" then
          if insn(24 downto 20)/="00000" then d.bad:='1';end if;
        elsif not(insn(31 downto 27)="00011" or insn(31 downto 27)="00000" or
          insn(31 downto 27)="00001" or insn(31 downto 27)="00100" or
          insn(31 downto 27)="01100" or insn(31 downto 27)="01000" or
          insn(31 downto 27)="10000" or insn(31 downto 27)="10100" or
          insn(31 downto 27)="11000" or insn(31 downto 27)="11100") then d.bad:='1';end if;
      when "1100011" =>
        d.uses1:='1';d.uses2:='1';d.branch:='1';
        d.imm:=sext(insn(31)&insn(7)&insn(30 downto 25)&insn(11 downto 8)&'0');
        if f3="010" or f3="011" then d.bad:='1';end if;
      when "1101111" =>
        d.wr:='1';d.jal:='1';d.imm:=sext(insn(31)&insn(19 downto 12)&insn(20)&insn(30 downto 21)&'0');
      when "1100111" =>
        d.uses1:='1';d.wr:='1';d.jalr:='1';
        if f3/="000" then d.bad:='1';end if;
      when "0001111" =>
        if f3="001" then d.fence_i:='1';
        elsif f3="000" then d.fence:='1';d.imm:=(others=>'0'); -- FENCE: orders loads after stores
        else d.bad:='1';end if;
      when "1110011" =>
        d.sys:='1';
        if f3/="000" and f3/="100" then d.wr:='1';end if;
      when others => d.bad:='1';
    end case;
    dec<=d;
  end process;

  ---------------------------------------------------------------------------
  -- Rename / dispatch.
  ---------------------------------------------------------------------------
  ra1<=rob_insn(to_integer(rob_head))(19 downto 15) when ser_pending='1' else fd_insn(19 downto 15);
  ra2<=fd_insn(24 downto 20);
  rv1<=regs(idx(ra1));rv2<=regs(idx(ra2));
  process(all)
    variable r,t:std_logic;variable v:word_t;variable tg:tag_t;
  begin
    -- Source 1.
    tg:=map_tag(idx(fd_insn(19 downto 15)));r:='1';v:=rv1;
    if fd_insn(19 downto 15)="00000" or dec.uses1='0' then v:=(others=>'0');
    elsif map_valid(idx(fd_insn(19 downto 15)))='1' then
      if rob_done(to_integer(tg))='1' then v:=rob_result(to_integer(tg));
      elsif c0_v='1' and c0_t=tg then v:=c0_d;
      elsif c1_v='1' and c1_t=tg then v:=c1_d;
      elsif c2_v='1' and c2_t=tg then v:=c2_d;
      else r:='0';end if;
    end if;
    s1_ready<=r;s1_val<=v;s1_tag<=tg;
    -- Source 2.
    tg:=map_tag(idx(fd_insn(24 downto 20)));r:='1';v:=rv2;
    if fd_insn(24 downto 20)="00000" or dec.uses2='0' then v:=(others=>'0');
    elsif map_valid(idx(fd_insn(24 downto 20)))='1' then
      if rob_done(to_integer(tg))='1' then v:=rob_result(to_integer(tg));
      elsif c0_v='1' and c0_t=tg then v:=c0_d;
      elsif c1_v='1' and c1_t=tg then v:=c1_d;
      elsif c2_v='1' and c2_t=tg then v:=c2_d;
      else r:='0';end if;
    end if;
    s2_ready<=r;s2_val<=v;s2_tag<=tg;
    -- First free issue-queue slot.
    t:='0';iq_free<=0;
    for k in IQ_N-1 downto 0 loop
      if iq_v(k)='0' then iq_free<=k;t:='1';end if;
    end loop;
    iq_free_ok<=t;
  end process;
  -- Serializing instructions (SYSTEM, FENCE.I, and anything that faults at
  -- decode) enter an empty ROB and stop further dispatch until they commit.
  disp_serial<=dec.sys or dec.fence_i or dec.bad or fd_err;
  disp_needs_iq<=(dec.alu or dec.branch or dec.jal or dec.jalr or dec.lui or dec.auipc or dec.m) and not disp_serial;
  disp_needs_lq<=dec.load and not disp_serial;
  disp_needs_sq<=(dec.store or dec.amo or dec.fence) and not disp_serial;
  dispatch<=fd_v and not stopped and not flush and not ex_redirect and not squash_pending and not ser_pending and
    flag(rob_count<ROB_N) and (not disp_needs_iq or iq_free_ok) and (not disp_needs_lq or flag(lq_count<LQ_N)) and
    (not disp_needs_sq or flag(sq_count<LQ_N)) and
    (not disp_serial or flag(rob_count=0));

  ---------------------------------------------------------------------------
  -- Issue: oldest ready op to the ALU, oldest ready M op to the M unit.
  ---------------------------------------------------------------------------
  -- One oldest-ready pick over ALU ops and, while the M unit is free, M ops.
  process(all)
    variable best:natural range 0 to IQ_N-1;variable got:boolean;variable r1,r2:boolean;
  begin
    best:=0;got:=false;
    for k in 0 to IQ_N-1 loop
      r1:=iq_s1r(k)='1' or hit(iq_s1t(k),c0_v,c0_t,c1_v,c1_t,c2_v,c2_t);
      r2:=iq_s2r(k)='1' or hit(iq_s2t(k),c0_v,c0_t,c1_v,c1_t,c2_v,c2_t);
      iq_ready(k)<=flag(iq_v(k)='1' and r1 and r2);
      if iq_v(k)='1' and r1 and r2 and (iq_m(k)='0' or m_busy='0') then
        if not got or age(iq_tag(k),rob_head)<age(iq_tag(best),rob_head) then best:=k;got:=true;end if;
      end if;
    end loop;
    sel_alu<=best;sel_m<=best;
    have_alu<=flag(got) and not iq_m(best) and not flush;
    have_m<=flag(got) and iq_m(best) and not flush;
  end process;
  -- Operands of the picked entry (captured, or bypassed from a result bus).
  process(all)
    variable a,b:word_t;
  begin
    a:=iq_s1v(sel_alu);b:=iq_s2v(sel_alu);
    if iq_s1r(sel_alu)='0' then
      if c0_v='1' and c0_t=iq_s1t(sel_alu) then a:=c0_d;elsif c1_v='1' and c1_t=iq_s1t(sel_alu) then a:=c1_d;else a:=c2_d;end if;
    end if;
    if iq_s2r(sel_alu)='0' then
      if c0_v='1' and c0_t=iq_s2t(sel_alu) then b:=c0_d;elsif c1_v='1' and c1_t=iq_s2t(sel_alu) then b:=c1_d;else b:=c2_d;end if;
    end if;
    issue_a<=a;issue_b<=b;
  end process;

  ---------------------------------------------------------------------------
  -- ALU execute stage (result bus 0).
  ---------------------------------------------------------------------------
  alu_b<=ex_imm when ex_useimm='1' else ex_b;
  alu: entity work.rv32_alu port map(a=>ex_a,b=>alu_b,op=>ex_op,sub_arith=>ex_sub,y=>alu_y);
  process(all)
    variable t:std_logic;variable tgt:word_t;
  begin
    t:='0';
    case ex_f3 is
      when "000" => t:=flag(ex_a=ex_b);
      when "001" => t:=flag(ex_a/=ex_b);
      when "100" => t:=flag(signed(ex_a)<signed(ex_b));
      when "101" => t:=flag(signed(ex_a)>=signed(ex_b));
      when "110" => t:=flag(unsigned(ex_a)<unsigned(ex_b));
      when "111" => t:=flag(unsigned(ex_a)>=unsigned(ex_b));
      when others => t:='0';
    end case;
    ex_taken<=t and ex_branch;
    if ex_jalr='1' then tgt:=add(ex_a,ex_imm);tgt(0):='0';else tgt:=add(ex_pc,ex_imm);end if;
    ex_target<=tgt;
    if ex_lui='1' then ex_result<=ex_imm;
    elsif ex_auipc='1' then ex_result<=add(ex_pc,ex_imm);
    elsif ex_jal='1' or ex_jalr='1' then ex_result<=add(ex_pc,x"00000004");
    else ex_result<=alu_y;end if;
    if (t='1' and ex_branch='1') or ex_jal='1' or ex_jalr='1' then ex_next<=tgt;
    else ex_next<=add(ex_pc,x"00000004");end if;
  end process;
  ex_misalign<=ex_v and flag(((ex_taken='1') or ex_jal='1' or ex_jalr='1') and ex_target(1 downto 0)/="00");
  ex_mis<=ex_v and (ex_branch or ex_jal or ex_jalr) and not ex_misalign and flag(ex_next/=ex_pred);
  -- Redirect at once unless an older branch already did (then this one is on
  -- the discarded path) or the commit stage flushes everything this cycle.
  ex_redirect<=ex_mis and not flush and
    (not squash_pending or flag(age(ex_tag,rob_head)<age(squash_tag,rob_head)));
  train_valid<=ex_v and (ex_branch or ex_jal or ex_jalr) and not ex_misalign;
  c0_v<=ex_v and not flush;c0_t<=ex_tag;c0_d<=ex_target when ex_misalign='1' else ex_result;

  ---------------------------------------------------------------------------
  -- Multiply/divide (result bus 1).
  ---------------------------------------------------------------------------
  -- The M unit starts from staging registers loaded at issue (one cycle later),
  -- keeping select/bypass apart from the divider's operand setup.
  m_unit:entity work.rv32_muldiv port map(clk,resetn,m_valid,m_op,m_a,m_b,m_ready,m_result);
  c1_v<=m_ready and m_busy and not m_discard and not flush;c1_t<=m_tag;c1_d<=m_result;

  ---------------------------------------------------------------------------
  -- Load/store unit (result bus 2): store-queue head at the ROB head, or the
  -- load-queue head when no older store-queue entry can overlap it.
  ---------------------------------------------------------------------------
  process(all)
    variable e,q:natural range 0 to LQ_N-1;variable a,b,c:word_t;variable r1,r2,r3:boolean;
    variable clear:std_logic;variable va:word_t;
  begin
    e:=to_integer(lq_head);q:=to_integer(sq_head);
    r1:=lq_s1r(e)='1' or hit(lq_s1t(e),c0_v,c0_t,c1_v,c1_t,c2_v,c2_t);
    a:=lq_s1v(e);
    if lq_s1r(e)='0' then
      if c0_v='1' and c0_t=lq_s1t(e) then a:=c0_d;elsif c1_v='1' and c1_t=lq_s1t(e) then a:=c1_d;else a:=c2_d;end if;
    end if;
    r2:=sq_s1r(q)='1' or hit(sq_s1t(q),c0_v,c0_t,c1_v,c1_t,c2_v,c2_t);
    r3:=sq_s2r(q)='1' or hit(sq_s2t(q),c0_v,c0_t,c1_v,c1_t,c2_v,c2_t);
    b:=sq_s1v(q);c:=sq_s2v(q);
    if sq_s1r(q)='0' then
      if c0_v='1' and c0_t=sq_s1t(q) then b:=c0_d;elsif c1_v='1' and c1_t=sq_s1t(q) then b:=c1_d;else b:=c2_d;end if;
    end if;
    if sq_s2r(q)='0' then
      if c0_v='1' and c0_t=sq_s2t(q) then c:=c0_d;elsif c1_v='1' and c1_t=sq_s2t(q) then c:=c1_d;else c:=c2_d;end if;
    end if;
    ld_base<=a;st_base<=b;st_operand<=c;
    ld_base_ready<=flag(r1);st_base_ready<=flag(r2);st_operand_ready<=flag(r3);
    ld_addr<=add(a,lq_imm(e));st_addr<=add(b,sq_imm(q));
    ld_at_head<=flag(rob_valid(to_integer(rob_head))='1' and lq_tag(e)=rob_head);
    st_at_head<=flag(rob_valid(to_integer(rob_head))='1' and sq_tag(q)=rob_head);
    -- Older store-queue entries must have a known, different word in the page;
    -- so must older store-buffer entries (committed ones are all older).
    va:=add(a,lq_imm(e));clear:='1';
    for k in 0 to LQ_N-1 loop
      if sq_v(k)='1' and age(sq_tag(k),rob_head)<age(lq_tag(e),rob_head) then
        if sq_fence(k)='1' or sq_s1r(k)='0' or add(sq_s1v(k),sq_imm(k))(11 downto 2)=va(11 downto 2) then clear:='0';end if;
      end if;
    end loop;
    for k in 0 to SB_N-1 loop
      if sb_v(k)='1' and (sb_c(k)='1' or age(sb_tag(k),rob_head)<age(lq_tag(e),rob_head)) and
        sb_pa(k)(11 downto 2)=va(11 downto 2) then clear:='0';end if;
    end loop;
    ld_clear<=clear;
    ld_mis<=flag((lq_f3(e)(1 downto 0)="01" and va(0)='1') or (lq_f3(e)(1 downto 0)="10" and va(1 downto 0)/="00"));
    va:=add(b,sq_imm(q));
    st_mis<=flag(sq_fence(q)='0' and ((sq_f3(q)(1 downto 0)="01" and va(0)='1') or (sq_f3(q)(1 downto 0)="10" and va(1 downto 0)/="00")));
  end process;
  -- The store-queue head goes first when it can (at the ROB head, or early),
  -- then the load-queue head. Not waiting on the load's checks keeps them off
  -- the address mux; early stores stop when the store buffer is full.
  st_plain<=sq_v(to_integer(sq_head)) and not sq_amo(to_integer(sq_head)) and not sq_fence(to_integer(sq_head));
  st_head_go<=flag(lsu_state=L_IDLE) and sq_v(to_integer(sq_head)) and st_at_head and not flush and
    ((sq_fence(to_integer(sq_head)) and sb_empty) or
     (sq_amo(to_integer(sq_head)) and sb_empty and st_base_ready and st_operand_ready) or
     (st_plain and st_base_ready and st_operand_ready and sb_space and (not sq_late(to_integer(sq_head)) or sb_empty)));
  st_early_go<=flag(lsu_state=L_IDLE) and st_plain and not st_at_head and not sq_late(to_integer(sq_head)) and
    st_base_ready and st_operand_ready and sb_space and not flush;
  st_go<=st_head_go or st_early_go;
  ld_go<=flag(lsu_state=L_IDLE) and lq_v(to_integer(lq_head)) and ld_base_ready and ld_clear and not st_go and not flush;
  -- Store buffer: the committed head drains whenever the unit is off the port.
  sb_empty<=not sb_v(to_integer(sb_head));
  sb_space<=not sb_v(to_integer(sb_tail));
  sb_want<=sb_v(to_integer(sb_head)) and sb_c(to_integer(sb_head));
  sb_port<=sb_hold or (sb_want and flag(lsu_state/=L_MEM and lsu_state/=L_DRAIN and lsu_state/=L_AMO));
  sb_accept<=sb_port and data_ready;
  lsu_ready<=data_ready and not sb_port;
  -- A store not at the ROB head only translates on a TLB hit.
  lsu_probe_miss<=flag(lsu_state=L_XLATE) and lsu_store and flag(lsu_tag/=rob_head) and not md_hit;
  lsu_kind<="11" when lsu_amo='1' and lsu_aop/="00010" and lsu_aop/="00011" else
    "10" when lsu_store='1' or (lsu_amo='1' and lsu_aop="00011") else "01";
  data_privilege<=csr_status(12 downto 11) when csr_priv="11" and csr_status(17)='1' else csr_priv;
  mmu_d_kind<=lsu_kind;
  md_valid<=flag(lsu_state=L_XLATE) and not flush and not lsu_probe_miss;
  pmp_d:entity work.rv32_pmp port map(address=>"00"&lsu_va,size=>'0'&lsu_f3(1 downto 0),access_kind=>lsu_kind,
    privilege=>data_privilege,cfg=>pmpcfg,pmpaddr=>pmpaddr,allowed=>data_allowed);
  data_pmp_fault<=flag(PRIVILEGED_ENABLE and not TRANSLATION_ENABLED) and not data_allowed;
  atomic_pma_fault<=lsu_amo and flag(not TRANSLATION_ENABLED and (lsu_va and ATOMIC_MASK)/=(ATOMIC_BASE and ATOMIC_MASK));
  -- Physical address in RAM (speculative loads allowed there).
  lsu_ram<=flag((md_address(31 downto 0) and LOAD_OOO_MASK)=(LOAD_OOO_BASE and LOAD_OOO_MASK)) when TRANSLATION_ENABLED else
    flag((lsu_va and LOAD_OOO_MASK)=(LOAD_OOO_BASE and LOAD_OOO_MASK));
  -- Load formatting.
  process(all)
    variable sh:word_t;
  begin
    sh:=std_logic_vector(shift_right(unsigned(data_read_value),8*to_integer(unsigned(lsu_pa(1 downto 0)))));
    case lsu_f3 is
      when "000" => lsu_value<=sext(sh(7 downto 0));
      when "001" => lsu_value<=sext(sh(15 downto 0));
      when "100" => lsu_value<=x"000000"&sh(7 downto 0);
      when "101" => lsu_value<=x"0000"&sh(15 downto 0);
      when others => lsu_value<=sh;
    end case;
  end process;
  -- Port request.
  atomic_valid<=flag(lsu_state=L_AMO);
  a_unit:entity work.rv32_atomic port map(clk,resetn,atomic_invalidate,atomic_valid,lsu_aop,lsu_pa,lsu_data,
    atomic_ready,atomic_result,atomic_error,atomic_mem_valid,atomic_mem_write,atomic_address,atomic_wdata,
    lsu_ready,data_read_value,data_error);
  process(all)
    variable shift:natural range 0 to 24;
  begin
    shift:=8*to_integer(unsigned(lsu_pa(1 downto 0)));
    if lsu_state=L_AMO then
      cpu_d_valid<=atomic_mem_valid;cpu_d_write<=atomic_mem_write;cpu_d_address<=atomic_address;
      cpu_d_data<=atomic_wdata;cpu_d_strobe<="1111";
    elsif sb_port='1' then
      cpu_d_valid<='1';cpu_d_write<='1';cpu_d_address<=sb_pa(to_integer(sb_head));
      cpu_d_data<=sb_wd(to_integer(sb_head));cpu_d_strobe<=sb_ws(to_integer(sb_head));
    else
      cpu_d_valid<=flag(lsu_state=L_MEM or lsu_state=L_DRAIN);cpu_d_write<=lsu_store;
      cpu_d_address<=lsu_pa(31 downto 2)&"00";
      cpu_d_data<=std_logic_vector(shift_left(unsigned(lsu_data),shift));
      case lsu_f3 is
        when "000" => cpu_d_strobe<=std_logic_vector(shift_left(to_unsigned(1,4),shift/8));
        when "001" => cpu_d_strobe<=std_logic_vector(shift_left(to_unsigned(3,4),shift/8));
        when others => cpu_d_strobe<="1111";
      end case;
    end if;
  end process;
  atomic_invalidate<=flush_redirect or (flag(lsu_state=L_MEM) and lsu_store and lsu_ready) or sb_accept or
    (pt_valid and pt_write and pt_ready);
  -- Result bus 2 is registered: a load/AMO value reaches the ROB at the edge
  -- it arrives and is broadcast the next cycle (keeps the cache hit out of
  -- wakeup/select/bypass). A consumer dispatched in between finds it in the ROB.
  lsu_answer<=not flush and ((flag(lsu_state=L_MEM) and not lsu_store and lsu_ready and not data_error) or
    (flag(lsu_state=L_AMO) and atomic_ready and not atomic_error));
  lsu_answer_d<=atomic_result when lsu_state=L_AMO else lsu_value;
  c2_v<=c2r_v and not flush;c2_t<=c2r_t;c2_d<=c2r_d;

  ---------------------------------------------------------------------------
  -- Commit.
  ---------------------------------------------------------------------------
  head_valid<=rob_valid(to_integer(rob_head));
  head_sys<=rob_sys(to_integer(rob_head)) or rob_fencei(to_integer(rob_head));
  -- A store/atomic at the head is in flight in the load/store unit.
  head_store_busy<=flag(lsu_state/=L_IDLE and lsu_state/=L_DRAIN and lsu_tag=rob_head);
  fencei_wait<=rob_fencei(to_integer(rob_head)) and not dstore_empty;
  -- SYSTEM instruction executing at the head (it is alone in the ROB).
  process(all)
    variable insn:word_t;variable f3:std_logic_vector(2 downto 0);variable c:natural;variable bad:std_logic;
  begin
    insn:=rob_insn(to_integer(rob_head));f3:=insn(14 downto 12);
    csr_address<=insn(31 downto 20);csr_op<=insn(13 downto 12);
    if insn(14)='1' then csr_source<=x"000000"&"000"&insn(19 downto 15);else csr_source<=rv1;end if;
    csr_write<=flag(insn(13 downto 12)="01" or insn(19 downto 15)/="00000");
    sys_exec<=head_valid and rob_sys(to_integer(rob_head)) and not rob_exc(to_integer(rob_head)) and not stopped and sb_empty;
    csr_valid<='0';csr_commit<='0';csr_mret<='0';csr_sret<='0';sys_trap<='0';sys_cause<=x"00000002";
    sys_wb<='0';sfence_now<='0';satp_write_now<='0';
    bad:='0';
    if not PRIVILEGED_ENABLE then
      bad:='1';
      if insn=x"00000073" then c:=11;elsif insn=x"00100073" then c:=3;else c:=2;end if;
      sys_cause<=std_logic_vector(to_unsigned(c,32));
    elsif f3/="000" and f3/="100" then
      csr_valid<=sys_exec;bad:=csr_bad;
      csr_commit<=sys_exec and not csr_bad;sys_wb<='1';
      satp_write_now<=sys_exec and not csr_bad and csr_write and flag(csr_address=x"180" or
        (unsigned(csr_address)>=16#3a0# and unsigned(csr_address)<=16#3ef#));
    elsif insn=x"00000073" then
      bad:='1';c:=11;if csr_priv="00" then c:=8;elsif csr_priv="01" then c:=9;end if;
      sys_cause<=std_logic_vector(to_unsigned(c,32));
    elsif insn=x"00100073" then bad:='1';sys_cause<=x"00000003";
    elsif insn=x"30200073" then
      bad:=flag(csr_priv/="11");csr_mret<=sys_exec and not bad;
    elsif insn=x"10200073" then
      bad:=flag(csr_priv="00" or (csr_priv="01" and csr_status(22)='1'));csr_sret<=sys_exec and not bad;
    elsif insn=x"10500073" then
      bad:=flag(csr_priv="00" or (csr_priv/="11" and csr_status(21)='1'));
    elsif (insn and x"fe007fff")=x"12000073" then
      bad:=flag(csr_priv="00" or (csr_priv="01" and csr_status(20)='1'));sfence_now<=sys_exec and not bad;
    else bad:='1';
    end if;
    sys_trap<=sys_exec and bad;
  end process;
  sys_result<=csr_read;
  -- Head exception: recorded fault, or a SYSTEM instruction that traps.
  head_exc_now<=head_valid and (rob_exc(to_integer(rob_head)) or sys_trap);
  head_cause<=sys_cause when sys_trap='1' else std_logic_vector(resize(unsigned(rob_cause(to_integer(rob_head))),32));
  head_tval<=x"00000000" when sys_trap='1' and (sys_cause=x"00000003" or unsigned(sys_cause)>=8) else
    rob_insn(to_integer(rob_head)) when sys_trap='1' or rob_cause(to_integer(rob_head))="00010" else
    rob_pc(to_integer(rob_head)) when rob_cause(to_integer(rob_head))="00001" or rob_cause(to_integer(rob_head))="01100" else
    rob_result(to_integer(rob_head));
  -- Interrupts are taken before the head instruction, never mid-access, and
  -- never once it has finished: a completed head commits first, because a
  -- store, AMO, SC or device access must not run a second time after the
  -- handler returns (a repeated SC fails after its write took effect).
  irq_take<=flag(PRIVILEGED_ENABLE) and csr_irq and head_valid and not head_store_busy and not stopped and
    not head_exc_now and flag(lsu_state/=L_AMO) and not rob_done(to_integer(rob_head));
  -- SYSTEM and FENCE.I wait for the store buffer (SFENCE.VMA, for one, must
  -- see page-table stores, and FENCE.I the stores to code).
  head_ready<=head_valid and (rob_done(to_integer(rob_head)) or head_sys) and not fencei_wait and
    not (head_sys and not sb_empty);
  trap_event<=flag(PRIVILEGED_ENABLE) and not stopped and (irq_take or (head_ready and head_exc_now));
  trap_cause<=csr_irq_cause when irq_take='1' else head_cause;
  trap_pc<=rob_pc(to_integer(rob_head));
  trap_tval<=x"00000000" when irq_take='1' else head_tval;
  commit<=head_ready and not head_exc_now and not irq_take and not stopped;
  -- Everything not yet committed is discarded on a trap, after a SYSTEM or
  -- FENCE.I instruction, and after a branch whose target was mispredicted.
  flush<=trap_event or (commit and (head_sys or rob_squash(to_integer(rob_head))));
  flush_redirect<=trap_event or (commit and head_sys);
  redirect_pc<=csr_redirect_pc when trap_event='1' or ((csr_mret or csr_sret)='1' and csr_return_bad='0') else
    add(rob_pc(to_integer(rob_head)),x"00000004");
  mmu_flush<=(sfence_now or satp_write_now) and commit;
  tlb_invalidate<=mmu_flush;
  -- Halted once committed stores have left the store buffer (stopping does not
  -- flush, so younger uncommitted stores may stay behind; they never drain).
  halted<=stopped and not sb_want;

  csrs:entity work.rv32_csr generic map(ENABLE_M=>ENABLE_M,ENABLE_A=>ENABLE_A,SV32_SUPPORTED=>TRANSLATION_ENABLED)
    port map(clk=>clk,resetn=>resetn,csr_valid=>csr_valid,csr_commit=>csr_commit and commit,csr_write=>csr_write,
      csr_address=>csr_address,csr_op=>csr_op,csr_source=>csr_source,csr_read=>csr_read,csr_illegal=>csr_bad,
      trap_valid=>trap_event,trap_interrupt=>irq_take,trap_cause=>trap_cause,trap_pc=>trap_pc,trap_tval=>trap_tval,
      mret=>csr_mret and commit,sret=>csr_sret and commit,return_illegal=>csr_return_bad,
      redirect_valid=>csr_redirect,redirect_pc=>csr_redirect_pc,
      retired=>commit,time_value=>time_value,events=>hpm_events,msip=>irq_msip,mtip=>irq_mtip,meip=>irq_meip,seip=>irq_seip,
      irq_pending=>csr_irq,wake_pending=>csr_wake,irq_cause=>csr_irq_cause,privilege=>csr_priv,status_out=>csr_status,satp_out=>csr_satp,
      pmpcfg=>pmpcfg,pmpaddr=>pmpaddr);
  hpm_now(0)<=fd_v and not dispatch;hpm_now(1)<=event_imiss;hpm_now(2)<=event_dmiss;hpm_now(3)<=ex_redirect;
  cycles<=std_logic_vector(cycle_count);instret<=std_logic_vector(retire_count);
  stall_cycles<=std_logic_vector(stall_count);mispredictions<=std_logic_vector(mispredict_count);

  -- Architectural register write at commit (single write port).
  process(clk) begin
    if rising_edge(clk) then
      if commit='1' and rob_wr(to_integer(rob_head))='1' and rob_rd(to_integer(rob_head))/="00000" then
        if rob_sys(to_integer(rob_head))='1' then regs(idx(rob_rd(to_integer(rob_head))))<=sys_result;
        else regs(idx(rob_rd(to_integer(rob_head))))<=rob_result(to_integer(rob_head));end if;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- State.
  ---------------------------------------------------------------------------
  process(clk)
    variable t,h:natural range 0 to ROB_N-1;variable k,e:natural;
    variable rcount:natural range 0 to ROB_N;variable lcount,scount:natural range 0 to LQ_N;
    variable lpop,spop:boolean;variable cause:natural;
    variable sbpush,sbmark:boolean;variable sbpa:word_t;
  begin
    if rising_edge(clk) then
      if resetn='0' then
        next_fetch<=RESET_PC;fetch_addr<=RESET_PC;fetch_busy<='0';fetch_drop<='0';
        fetch_permission<='1';fetch_xerr<='0';fq_head<=0;fq_count<=0;fetch_pred_next<=RESET_PC;
        rob_valid<=(others=>'0');rob_head<=(others=>'0');rob_tail<=(others=>'0');rob_count<=0;
        iq_v<=(others=>'0');lq_v<=(others=>'0');lq_head<=(others=>'0');lq_tail<=(others=>'0');lq_count<=0;
        sq_v<=(others=>'0');sq_head<=(others=>'0');sq_tail<=(others=>'0');sq_count<=0;lsu_from_sq<='0';
        map_valid<=(others=>'0');ex_v<='0';m_busy<='0';m_discard<='0';lsu_state<=L_IDLE;
        squash_pending<='0';ser_pending<='0';stopped<='0';
        sb_v<=(others=>'0');sb_c<=(others=>'0');sb_head<=(others=>'0');sb_tail<=(others=>'0');sb_cptr<=(others=>'0');
        sb_hold<='0';
        fault_pc<=(others=>'0');fault_cause<=(others=>'0');
        cycle_count<=(others=>'0');retire_count<=(others=>'0');stall_count<=(others=>'0');mispredict_count<=(others=>'0');
        retire_valid<='0';retire_pc<=(others=>'0');retire_insn<=(others=>'0');retire_data<=(others=>'0');
        retire_rd<=(others=>'0');hpm_events<=(others=>'0');icache_invalidate<='0';
      else
        cycle_count<=cycle_count+1;retire_valid<='0';hpm_events<=hpm_now;icache_invalidate<='0';
        if fd_v='1' and dispatch='0' then stall_count<=stall_count+1;end if;
        if ex_redirect='1' then mispredict_count<=mispredict_count+1;end if;
        rcount:=rob_count;lcount:=lq_count;scount:=sq_count;lpop:=false;spop:=false;
        sbpush:=false;sbmark:=false;sbpa:=lsu_pa;

        -------------------------------------------------------------------
        -- Front end.
        if fetch_done='1' then fetch_busy<='0';fetch_drop<='0';end if;
        if fetch_issue='1' then
          fetch_addr<=next_fetch;next_fetch<=predicted_target;fetch_pred_next<=predicted_target;fetch_busy<='1';
          fetch_pa<=mi_address(31 downto 0);fetch_xerr<=mi_error or pma_i_error;fetch_xpage<=mi_page;
          if PRIVILEGED_ENABLE and not TRANSLATION_ENABLED then fetch_permission<=instruction_allowed;else fetch_permission<='1';end if;
        end if;
        if front_flush='1' then
          fq_count<=0;next_fetch<=frontend_target;
          if (fetch_busy='1' and i_complete='0') or fetch_issue='1' then fetch_drop<='1';end if;
          if fetch_issue='1' then fetch_busy<='1';end if;
        else
          if fq_push='1' then
            fq_pc((fq_head+fq_count) mod FQ_DEPTH)<=fetch_addr;fq_pred((fq_head+fq_count) mod FQ_DEPTH)<=fetch_pred_next;
            if fetch_error='0' then fq_insn((fq_head+fq_count) mod FQ_DEPTH)<=i_rdata;
            else fq_insn((fq_head+fq_count) mod FQ_DEPTH)<=(others=>'0');end if;
            fq_err((fq_head+fq_count) mod FQ_DEPTH)<=fetch_error;fq_pf((fq_head+fq_count) mod FQ_DEPTH)<=fetch_page_fault;
          end if;
          if fq_pop='1' then fq_head<=(fq_head+1) mod FQ_DEPTH;end if;
          if fq_push='1' and fq_pop='0' then fq_count<=fq_count+1;
          elsif fq_push='0' and fq_pop='1' then fq_count<=fq_count-1;end if;
        end if;
        if stopped='1' then fetch_drop<='1';end if;

        -------------------------------------------------------------------
        -- Result buses: wake waiting operands and finish ROB entries.
        for k in 0 to IQ_N-1 loop
          if iq_s1r(k)='0' then
            if c0_v='1' and c0_t=iq_s1t(k) then iq_s1v(k)<=c0_d;iq_s1r(k)<='1';
            elsif c1_v='1' and c1_t=iq_s1t(k) then iq_s1v(k)<=c1_d;iq_s1r(k)<='1';
            elsif c2_v='1' and c2_t=iq_s1t(k) then iq_s1v(k)<=c2_d;iq_s1r(k)<='1';end if;
          end if;
          if iq_s2r(k)='0' then
            if c0_v='1' and c0_t=iq_s2t(k) then iq_s2v(k)<=c0_d;iq_s2r(k)<='1';
            elsif c1_v='1' and c1_t=iq_s2t(k) then iq_s2v(k)<=c1_d;iq_s2r(k)<='1';
            elsif c2_v='1' and c2_t=iq_s2t(k) then iq_s2v(k)<=c2_d;iq_s2r(k)<='1';end if;
          end if;
        end loop;
        for k in 0 to LQ_N-1 loop
          if lq_s1r(k)='0' then
            if c0_v='1' and c0_t=lq_s1t(k) then lq_s1v(k)<=c0_d;lq_s1r(k)<='1';
            elsif c1_v='1' and c1_t=lq_s1t(k) then lq_s1v(k)<=c1_d;lq_s1r(k)<='1';
            elsif c2_v='1' and c2_t=lq_s1t(k) then lq_s1v(k)<=c2_d;lq_s1r(k)<='1';end if;
          end if;
          if sq_s1r(k)='0' then
            if c0_v='1' and c0_t=sq_s1t(k) then sq_s1v(k)<=c0_d;sq_s1r(k)<='1';
            elsif c1_v='1' and c1_t=sq_s1t(k) then sq_s1v(k)<=c1_d;sq_s1r(k)<='1';
            elsif c2_v='1' and c2_t=sq_s1t(k) then sq_s1v(k)<=c2_d;sq_s1r(k)<='1';end if;
          end if;
          if sq_s2r(k)='0' then
            if c0_v='1' and c0_t=sq_s2t(k) then sq_s2v(k)<=c0_d;sq_s2r(k)<='1';
            elsif c1_v='1' and c1_t=sq_s2t(k) then sq_s2v(k)<=c1_d;sq_s2r(k)<='1';
            elsif c2_v='1' and c2_t=sq_s2t(k) then sq_s2v(k)<=c2_d;sq_s2r(k)<='1';end if;
          end if;
        end loop;
        -- ALU stage completes its entry (exception for a misaligned target).
        if ex_v='1' then
          t:=to_integer(ex_tag);
          rob_done(t)<='1';rob_result(t)<=c0_d;
          if ex_misalign='1' then rob_exc(t)<='1';rob_cause(t)<="00000";end if;
          if ex_mis='1' then rob_squash(t)<='1';end if;
        end if;
        if ex_redirect='1' then squash_pending<='1';squash_tag<=ex_tag;end if;
        if c1_v='1' then rob_done(to_integer(c1_t))<='1';rob_result(to_integer(c1_t))<=c1_d;end if;
        if m_ready='1' then m_busy<='0';m_discard<='0';end if;

        -------------------------------------------------------------------
        -- Registered result bus 2.
        c2r_v<=lsu_answer;c2r_t<=lsu_tag;c2r_d<=lsu_answer_d;
        if flush='1' then c2r_v<='0';end if;
        -- Issue.
        ex_v<='0';
        if have_alu='1' then
          k:=sel_alu;
          iq_v(k)<='0';ex_v<='1';ex_tag<=iq_tag(k);
          ex_branch<=iq_branch(k);ex_jal<=iq_jal(k);ex_jalr<=iq_jalr(k);ex_lui<=iq_lui(k);ex_auipc<=iq_auipc(k);
          ex_useimm<=iq_useimm(k);ex_sub<=iq_sub(k);ex_op<=iq_op(k);ex_f3<=iq_f3(k);
          ex_imm<=iq_imm(k);ex_pc<=iq_pc(k);ex_pred<=iq_pred(k);
          ex_a<=issue_a;ex_b<=issue_b;
        end if;
        m_valid<='0';
        if have_m='1' then
          iq_v(sel_m)<='0';m_busy<='1';m_discard<='0';m_tag<=iq_tag(sel_m);
          m_valid<='1';m_a<=issue_a;m_b<=issue_b;m_op<=iq_f3(sel_m);
        end if;

        -------------------------------------------------------------------
        -- Load/store unit.
        case lsu_state is
          when L_IDLE =>
            if st_go='1' then
              e:=to_integer(sq_head);t:=to_integer(sq_tag(e));
              lsu_from_sq<='1';lsu_tag<=sq_tag(e);lsu_f3<=sq_f3(e);lsu_aop<=sq_aop(e);
              lsu_load<='0';lsu_store<=not sq_amo(e);lsu_amo<=sq_amo(e);
              lsu_va<=st_addr;lsu_pa<=st_addr;lsu_data<=st_operand;lsu_mis<=st_mis;
              if sq_fence(e)='1' then rob_done(t)<='1';spop:=true;
              elsif st_mis='1' or not TRANSLATION_ENABLED then lsu_state<=L_READY;
              else lsu_state<=L_XLATE;end if;
            elsif ld_go='1' then
              e:=to_integer(lq_head);t:=to_integer(lq_tag(e));
              lsu_from_sq<='0';lsu_tag<=lq_tag(e);lsu_f3<=lq_f3(e);lsu_aop<=(others=>'0');
              lsu_load<='1';lsu_store<='0';lsu_amo<='0';
              lsu_va<=ld_addr;lsu_pa<=ld_addr;lsu_data<=(others=>'0');lsu_mis<=ld_mis;
              if ld_mis='1' or not TRANSLATION_ENABLED then lsu_state<=L_READY;
              else lsu_state<=L_XLATE;end if;
            end if;
          when L_XLATE =>
            if flush='1' then lsu_state<=L_IDLE;
            elsif lsu_probe_miss='1' then
              -- Not in the TLB: the store waits for the ROB head.
              sq_late(to_integer(sq_head))<='1';lsu_state<=L_IDLE;
            elsif md_ready='1' then
              lsu_pa<=md_address(31 downto 0);
              if md_error='1' then
                -- Recorded next cycle (keeps the translation off the ROB write).
                lsu_fault_page<=md_page;lsu_state<=L_FAULT;
              -- Translated: go straight to the access when allowed.
              elsif lsu_amo='1' then lsu_state<=L_AMO;
              -- A store is placed from registers next cycle (keeps the TLB
              -- lookup off the store-buffer write).
              elsif lsu_store='1' then lsu_ram_r<=lsu_ram;lsu_state<=L_READY;
              elsif lsu_ram='1' or (lsu_tag=rob_head and sb_empty='1') then lsu_state<=L_MEM;
              else lsu_state<=L_READY;end if;
            end if;
          when L_READY =>
            -- Untranslated checks, and device loads waiting for the head.
            if flush='1' then lsu_state<=L_IDLE;
            elsif lsu_mis='1' then
              -- Misaligned: LR and loads report a load fault, the rest a store fault.
              t:=to_integer(lsu_tag);rob_done(t)<='1';rob_exc(t)<='1';rob_result(t)<=lsu_va;
              if lsu_load='1' or (lsu_amo='1' and lsu_aop="00010") then rob_cause(t)<="00100";
              else rob_cause(t)<="00110";end if;
              if lsu_from_sq='1' then spop:=true;else lpop:=true;end if;
              lsu_state<=L_IDLE;
            elsif data_pmp_fault='1' or atomic_pma_fault='1' then
              t:=to_integer(lsu_tag);rob_done(t)<='1';rob_exc(t)<='1';rob_result(t)<=lsu_va;
              if lsu_kind="01" then rob_cause(t)<="00101";else rob_cause(t)<="00111";end if;
              if lsu_from_sq='1' then spop:=true;else lpop:=true;end if;
              lsu_state<=L_IDLE;
            elsif lsu_amo='1' then lsu_state<=L_AMO;
            elsif lsu_store='1' then
              -- Translated (lsu_pa, lsu_ram_r) or untranslated store.
              if (TRANSLATION_ENABLED and lsu_ram_r='1') or (not TRANSLATION_ENABLED and lsu_ram='1') then
                sbpush:=true;sbpa:=lsu_pa;
                rob_done(to_integer(lsu_tag))<='1';spop:=true;lsu_state<=L_IDLE;
              elsif lsu_tag=rob_head and sb_empty='1' then lsu_state<=L_MEM;
              else sq_late(to_integer(sq_head))<='1';lsu_state<=L_IDLE;end if;
            elsif (not TRANSLATION_ENABLED and lsu_ram='1') or (lsu_tag=rob_head and sb_empty='1') then lsu_state<=L_MEM;
            -- A device load not yet at the head (or behind buffered stores)
            -- frees the unit and is retried from the queue later.
            else lsu_state<=L_IDLE;
            end if;
          when L_MEM =>
            if lsu_ready='1' then
              t:=to_integer(lsu_tag);
              if flush='1' then null;
              elsif data_error='1' then
                rob_done(t)<='1';rob_exc(t)<='1';rob_result(t)<=lsu_va;
                if lsu_store='1' then rob_cause(t)<="00111";else rob_cause(t)<="00101";end if;
              else rob_done(t)<='1';if lsu_store='0' then rob_result(t)<=lsu_answer_d;end if;end if;
              if flush='0' then
                if lsu_from_sq='1' then spop:=true;else lpop:=true;end if;
              end if;
              lsu_state<=L_IDLE;
            elsif flush='1' then lsu_state<=L_DRAIN;
            end if;
          when L_DRAIN =>
            if lsu_ready='1' then lsu_state<=L_IDLE;end if;
          when L_FAULT =>
            if flush='1' then lsu_state<=L_IDLE;
            else
              t:=to_integer(lsu_tag);rob_done(t)<='1';rob_exc(t)<='1';rob_result(t)<=lsu_va;
              if lsu_kind="01" then
                if lsu_fault_page='1' then rob_cause(t)<="01101";else rob_cause(t)<="00101";end if;
              else
                if lsu_fault_page='1' then rob_cause(t)<="01111";else rob_cause(t)<="00111";end if;
              end if;
              if lsu_from_sq='1' then spop:=true;else lpop:=true;end if;
              lsu_state<=L_IDLE;
            end if;
          when L_AMO =>
            if atomic_ready='1' then
              t:=to_integer(lsu_tag);rob_done(t)<='1';
              if atomic_error='1' then
                rob_exc(t)<='1';rob_result(t)<=lsu_va;
                if lsu_kind="01" then rob_cause(t)<="00101";else rob_cause(t)<="00111";end if;
              else rob_result(t)<=lsu_answer_d;end if;
              spop:=true;lsu_state<=L_IDLE;
            end if;
        end case;
        if spop then sq_v(to_integer(sq_head))<='0';sq_head<=sq_head+1;scount:=scount-1;end if;
        if lpop then lq_v(to_integer(lq_head))<='0';lq_head<=lq_head+1;lcount:=lcount-1;end if;

        -------------------------------------------------------------------
        -- Store buffer: push a translated store, drain the committed head.
        -- (A push only happens without flush, into a free tail slot, and the
        -- head being drained is committed, so these never touch one entry.)
        if sbpush then
          e:=to_integer(sb_tail);
          sb_v(e)<='1';sb_c(e)<='0';sb_tag(e)<=lsu_tag;sb_pa(e)<=sbpa(31 downto 2)&"00";
          sb_wd(e)<=st_wdata(lsu_data,sbpa(1 downto 0));sb_ws(e)<=st_wstrb(lsu_f3,sbpa(1 downto 0));
          sb_tail<=sb_tail+1;
        end if;
        -- Bus errors of buffered (RAM) stores cannot be reported; as with the
        -- write-combining buffer, the region must be RAM.
        sb_hold<=sb_port and not data_ready;
        if sb_accept='1' then sb_v(to_integer(sb_head))<='0';sb_head<=sb_head+1;end if;

        -------------------------------------------------------------------
        -- Commit.
        h:=to_integer(rob_head);
        if trap_event='1' then
          null; -- handled in the flush below
        elsif head_ready='1' and head_exc_now='1' and not PRIVILEGED_ENABLE then
          stopped<='1';fault_pc<=rob_pc(h);fault_cause<=head_cause;
        end if;
        if trap_event='1' then fault_pc<=trap_pc;fault_cause<=trap_cause;end if;
        if commit='1' then
          rob_valid(h)<='0';rob_head<=rob_head+1;rcount:=rcount-1;
          retire_count<=retire_count+1;retire_valid<='1';retire_pc<=rob_pc(h);retire_insn<=rob_insn(h);
          retire_rd<=(others=>'0');
          if rob_wr(h)='1' then retire_rd<=rob_rd(h);end if;
          if rob_sys(h)='1' then retire_data<=sys_result;else retire_data<=rob_result(h);end if;
          if rob_wr(h)='1' and map_valid(idx(rob_rd(h)))='1' and map_tag(idx(rob_rd(h)))=rob_head then
            map_valid(idx(rob_rd(h)))<='0';
          end if;
          if rob_fencei(h)='1' then icache_invalidate<='1';end if;
          -- A buffered store commits: its entry is the oldest uncommitted one.
          if sb_v(to_integer(sb_cptr))='1' and sb_c(to_integer(sb_cptr))='0' and sb_tag(to_integer(sb_cptr))=rob_head then
            sb_c(to_integer(sb_cptr))<='1';sb_cptr<=sb_cptr+1;sbmark:=true;
          end if;
          if rob_squash(h)='1' then squash_pending<='0';end if;
          if head_sys='1' then ser_pending<='0';end if;
        end if;

        -------------------------------------------------------------------
        -- Dispatch.
        if dispatch='1' and flush='0' then
          t:=to_integer(rob_tail);
          rob_valid(t)<='1';rob_pc(t)<=fd_pc;rob_insn(t)<=fd_insn;rob_rd(t)<=fd_insn(11 downto 7);
          rob_wr(t)<=dec.wr and not dec.bad and not fd_err;rob_squash(t)<='0';
          rob_store(t)<=dec.store;rob_lsu(t)<=disp_needs_lq or disp_needs_sq;
          rob_sys(t)<=dec.sys and not dec.bad and not fd_err;rob_fencei(t)<=dec.fence_i and not dec.bad and not fd_err;
          rob_exc(t)<='0';rob_done(t)<='0';
          if fd_err='1' then
            rob_exc(t)<='1';rob_done(t)<='1';
            if fd_pf='1' then rob_cause(t)<="01100";else rob_cause(t)<="00001";end if;
          elsif dec.bad='1' then
            rob_exc(t)<='1';rob_done(t)<='1';rob_cause(t)<="00010";
          elsif dec.fence_i='1' then rob_done(t)<='1';
          end if;
          rob_tail<=rob_tail+1;rcount:=rcount+1;
          if disp_serial='1' then ser_pending<='1';end if;
          if dec.wr='1' and dec.bad='0' and fd_err='0' and fd_insn(11 downto 7)/="00000" then
            map_valid(idx(fd_insn(11 downto 7)))<='1';map_tag(idx(fd_insn(11 downto 7)))<=rob_tail;
          end if;
          if disp_needs_iq='1' then
            k:=iq_free;
            iq_v(k)<='1';iq_tag(k)<=rob_tail;iq_m(k)<=dec.m;iq_alu(k)<=dec.alu;iq_branch(k)<=dec.branch;
            iq_jal(k)<=dec.jal;iq_jalr(k)<=dec.jalr;iq_lui(k)<=dec.lui;iq_auipc(k)<=dec.auipc;
            iq_useimm(k)<=dec.useimm;iq_sub(k)<=dec.sub;iq_op(k)<=dec.aluop;iq_f3(k)<=fd_insn(14 downto 12);
            iq_imm(k)<=dec.imm;iq_pc(k)<=fd_pc;iq_pred(k)<=fd_pred;
            iq_s1r(k)<=s1_ready;iq_s1t(k)<=s1_tag;iq_s1v(k)<=s1_val;
            iq_s2r(k)<=s2_ready;iq_s2t(k)<=s2_tag;iq_s2v(k)<=s2_val;
          end if;
          if disp_needs_lq='1' then
            e:=to_integer(lq_tail);
            lq_v(e)<='1';lq_tag(e)<=rob_tail;lq_f3(e)<=fd_insn(14 downto 12);lq_imm(e)<=dec.imm;
            lq_s1r(e)<=s1_ready;lq_s1t(e)<=s1_tag;lq_s1v(e)<=s1_val;
            lq_tail<=lq_tail+1;lcount:=lcount+1;
          end if;
          if disp_needs_sq='1' then
            e:=to_integer(sq_tail);
            sq_v(e)<='1';sq_tag(e)<=rob_tail;sq_amo(e)<=dec.amo;sq_fence(e)<=dec.fence;
            sq_f3(e)<=fd_insn(14 downto 12);sq_imm(e)<=dec.imm;sq_aop(e)<=fd_insn(31 downto 27);sq_late(e)<='0';
            sq_s1r(e)<=s1_ready;sq_s1t(e)<=s1_tag;sq_s1v(e)<=s1_val;
            sq_s2r(e)<=s2_ready;sq_s2t(e)<=s2_tag;sq_s2v(e)<=s2_val;
            if dec.fence='1' then sq_s1r(e)<='1';sq_s2r(e)<='1';end if;
            sq_tail<=sq_tail+1;scount:=scount+1;
          end if;
        end if;

        -------------------------------------------------------------------
        -- Flush: discard everything not yet committed.
        if flush='1' then
          rob_valid<=(others=>'0');iq_v<=(others=>'0');lq_v<=(others=>'0');map_valid<=(others=>'0');
          if commit='1' then rob_tail<=rob_head+1;rob_head<=rob_head+1;
          else rob_tail<=rob_head;end if;
          rcount:=0;
          lq_tail<=lq_head;lcount:=0;sq_v<=(others=>'0');sq_tail<=sq_head;scount:=0;
          if lpop then lq_head<=lq_head+1;lq_tail<=lq_head+1;end if;
          if spop then sq_head<=sq_head+1;sq_tail<=sq_head+1;end if;
          ex_v<='0';squash_pending<='0';ser_pending<='0';
          -- Uncommitted buffered stores go; committed ones still drain.
          for k in 0 to SB_N-1 loop
            if sb_c(k)='0' and not (sbmark and k=to_integer(sb_cptr)) then sb_v(k)<='0';end if;
          end loop;
          if sbmark then sb_tail<=sb_cptr+1;else sb_tail<=sb_cptr;end if;
          if m_busy='1' and m_ready='0' then m_discard<='1';end if;
          if have_m='1' then m_discard<='1';end if;
        end if;
        rob_count<=rcount;lq_count<=lcount;sq_count<=scount;
      end if;
    end if;
  end process;
end architecture;
