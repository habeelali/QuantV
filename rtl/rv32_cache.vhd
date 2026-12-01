-- Physically addressed, direct-mapped blocking cache.
-- Write-through / no-write-allocate; error responses never allocate a line.
-- Line fills are flagged with mem_burst (whole line, base first, one
-- completion per word), so the AXI bridge reads them as one burst.
-- Invalidation suppresses an in-flight fill allocation and starts a sweep
-- that clears every tag one line per cycle (reset sweeps too); no request
-- hits while the sweep runs. Any accepted request still completes (caller
-- drains/discards if needed). Each tag RAM word is the line base with bit 0
-- as the valid flag (line bases are aligned), so tags and valid bits are one
-- LUT RAM with one write port.
-- req_hint names the address the requester expects to present next cycle.
-- The data RAM reads that word one cycle early, so a correctly hinted read hit
-- completes in the cycle it is presented. A wrong or absent hint only costs the
-- registered READ/LOOKUP path. Hints never change architectural results.
--
-- Write combining (WRITE_COMBINE, writes inside COMBINE_BASE/COMBINE_MASK):
-- such a write completes in the cycle it is presented by merging into a
-- one-line buffer (and into the cached line on a hit), so the line RAM always
-- holds the newest data. The buffer goes downstream as one whole-line write
-- (mem_burst, one completion per word, unwritten bytes with zero strobes)
-- when the line is complete, when a write to another line arrives, before
-- any read miss or uncached access, and after FLUSH_IDLE quiet cycles.
-- wc_empty tells the core when nothing is buffered (FENCE.I waits for it);
-- flush_request (an instruction-cache fill waiting on wc_empty) empties the
-- buffer at the next opportunity, so instruction fetch also sees the stores.
-- Errors of combined writes cannot be reported; keep the region to RAM.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.rv32_pkg.all;
entity rv32_cache is
  generic(BYPASS:boolean:=false;INDEX_BITS:positive:=8;LINE_BITS:positive:=2;
    CACHE_BASE:std_logic_vector(31 downto 0):=x"08000000";
    CACHE_MASK:std_logic_vector(31 downto 0):=x"f8000000";
    WRITE_COMBINE:boolean:=false;
    COMBINE_BASE:std_logic_vector(31 downto 0):=x"08000000";
    COMBINE_MASK:std_logic_vector(31 downto 0):=x"f8000000";
    FLUSH_IDLE:positive:=16);
  port(clk,resetn,invalidate:in std_logic;
    req_valid,req_write:in std_logic;req_addr,req_wdata:in std_logic_vector(31 downto 0);
    req_wstrb:in std_logic_vector(3 downto 0);
    req_ready:out std_logic;req_rdata:out std_logic_vector(31 downto 0);req_error:out std_logic;
    mem_valid,mem_write:out std_logic;mem_addr,mem_wdata:out std_logic_vector(31 downto 0);
    mem_wstrb:out std_logic_vector(3 downto 0);
    mem_ready:in std_logic;mem_rdata:in std_logic_vector(31 downto 0);mem_error:in std_logic;
    hits,misses:out std_logic_vector(63 downto 0);miss_event:out std_logic:='0';
    req_hint:in std_logic_vector(31 downto 0):=(others=>'0');
    mem_burst:out std_logic;wc_empty:out std_logic;
    flush_request:in std_logic:='0');
end entity;
architecture rtl of rv32_cache is
  constant LINES:positive:=2**INDEX_BITS;
  constant LINE_WORDS:positive:=2**LINE_BITS;
  type data_t is array(0 to LINES*LINE_WORDS-1) of word_t;
  type tags_t is array(0 to LINES-1) of word_t;
  type state_t is(IDLE,READ,LOOKUP,FILL,DOWNSTREAM,RESPOND,FLUSH);
  attribute ram_style:string;
  type strobes_t is array(0 to 2**LINE_BITS-1) of std_logic_vector(3 downto 0);
  type line_words_t is array(0 to 2**LINE_BITS-1) of word_t;
  signal wc_valid:std_logic:='0';
  signal wc_base:word_t:=(others=>'0');
  signal wc_data:line_words_t:=(others=>(others=>'0'));
  signal wc_strb:strobes_t:=(others=>(others=>'0'));
  signal wc_idle:natural range 0 to FLUSH_IDLE:=0;
  signal combinable,merge,wc_full,wc_conflict:std_logic;
  signal state:state_t:=IDLE;
  signal data:data_t;
  signal tags:tags_t:=(others=>(others=>'0'));
  attribute ram_style of tags:signal is "distributed";
  signal sweeping:std_logic:='1';
  signal sweep_index:natural range 0 to LINES-1:=0;
  signal tag_we,sm_we:std_logic;signal tag_index,sm_index:natural range 0 to LINES-1;signal tag_data,sm_data:word_t;
  signal address,write_data,cache_word,response_data:word_t:=(others=>'0');
  signal strobe:std_logic_vector(3 downto 0):=(others=>'0');
  signal writing,hit,cacheable,suppress_fill,response_error:std_logic:='0';
  signal beat:natural range 0 to LINE_WORDS-1:=0;
  signal hit_count,miss_count:unsigned(63 downto 0):=(others=>'0');
  signal ram_address:natural range 0 to LINES*LINE_WORDS-1:=0;
  signal ram_write:std_logic_vector(3 downto 0);
  signal ram_data:word_t;
  signal ram_hint:std_logic;
  signal pre_valid:std_logic:='0';
  signal pre_index:natural range 0 to LINES*LINE_WORDS-1:=0;
  signal request_cacheable,request_hit,fast_hit:std_logic;
  attribute ram_style of data:signal is "block";
  function line_index(a:word_t) return natural is
  begin return to_integer(unsigned(a(INDEX_BITS+LINE_BITS+1 downto LINE_BITS+2)));end;
  function word_index(a:word_t) return natural is
  begin return to_integer(unsigned(a(INDEX_BITS+LINE_BITS+1 downto 2)));end;
  function line_base(a:word_t) return word_t is
    variable v:word_t:=a;
  begin v(LINE_BITS+1 downto 0):=(others=>'0');return v;end;
begin
  assert INDEX_BITS+LINE_BITS<=16 report "cache size exceeds intended configuration" severity failure;
  request_cacheable<=flag(not BYPASS and (req_addr and CACHE_MASK)=(CACHE_BASE and CACHE_MASK));
  combinable<=flag(WRITE_COMBINE and (req_addr and COMBINE_MASK)=(COMBINE_BASE and COMBINE_MASK)) and
    req_write and request_cacheable;
  -- A combinable write merges unless a different line is buffered.
  merge<=flag(state=IDLE) and req_valid and combinable and (not wc_valid or flag(wc_base=line_base(req_addr)));
  -- Anything else that needs the lower port first empties the buffer.
  wc_conflict<=wc_valid and req_valid and not merge and not (fast_hit) and
    not (not req_write and request_cacheable and request_hit);
  process(all)
    variable full:std_logic;
  begin
    full:='1';
    for w in 0 to LINE_WORDS-1 loop if wc_strb(w)/="1111" then full:='0';end if;end loop;
    wc_full<=full;
  end process;
  wc_empty<=not wc_valid and flag(state/=FLUSH);
  request_hit<=flag(tags(line_index(req_addr))=(line_base(req_addr) or x"00000001")) and not invalidate and not sweeping;
  fast_hit<=flag(state=IDLE) and req_valid and not req_write and request_cacheable and request_hit and
    pre_valid and flag(pre_index=word_index(req_addr));
  req_ready<='1' when fast_hit='1' or merge='1' or state=LOOKUP or state=RESPOND or (state=DOWNSTREAM and mem_ready='1') else '0';
  req_rdata<=mem_rdata when state=DOWNSTREAM else response_data when state=RESPOND else cache_word;
  req_error<=mem_error when state=DOWNSTREAM else response_error when state=RESPOND else '0';
  mem_valid<='1' when state=FILL or state=DOWNSTREAM or state=FLUSH else '0';
  -- A fill reads the whole line from its base, one completion per word: the
  -- lower port may serve it as a single burst.
  mem_burst<='1' when state=FILL or state=FLUSH else '0';
  mem_write<=writing when state=DOWNSTREAM else '1' when state=FLUSH else '0';
  mem_addr<=add(line_base(address),std_logic_vector(to_unsigned(beat*4,32))) when state=FILL else
    add(wc_base,std_logic_vector(to_unsigned(beat*4,32))) when state=FLUSH else address;
  mem_wdata<=wc_data(beat) when state=FLUSH else write_data;
  mem_wstrb<=strobe when state=DOWNSTREAM else wc_strb(beat) when state=FLUSH else "0000";
  hits<=std_logic_vector(hit_count);misses<=std_logic_vector(miss_count);
  miss_event<=flag(state=IDLE) and req_valid and request_cacheable and not request_hit;
  -- One explicit physical RAM port with byte writes. When no fill, write hit
  -- or slow read needs it, the port reads the hinted word for the next cycle.
  process(all)
  begin
    ram_address<=word_index(req_hint);ram_write<="0000";ram_data<=mem_rdata;ram_hint<='1';
    if merge='1' and request_hit='1' then
      ram_address<=word_index(req_addr);ram_data<=req_wdata;ram_write<=req_wstrb;ram_hint<='0';
    elsif state=READ then
      ram_address<=word_index(address);ram_hint<='0';
    elsif state=FILL and mem_ready='1' and mem_error='0' then
      ram_address<=line_index(address)*LINE_WORDS+beat;ram_write<="1111";ram_hint<='0';
    elsif state=DOWNSTREAM and mem_ready='1' and writing='1' and cacheable='1' and hit='1' and
          mem_error='0' and suppress_fill='0' and invalidate='0' then
      ram_address<=word_index(address);ram_data<=write_data;ram_write<=strobe;ram_hint<='0';
    end if;
  end process;
  process(all)
  begin
    sm_we<='0';sm_index<=line_index(address);sm_data<=(others=>'0');
    case state is
      when IDLE =>
        -- A miss that starts a fill drops the old line first.
        if req_valid='1' and fast_hit='0' and merge='0' and wc_conflict='0' and req_write='0' and
           request_cacheable='1' and request_hit='0' then
          sm_we<='1';sm_index<=line_index(req_addr);
        end if;
      when READ =>
        if suppress_fill='1' or invalidate='1' then sm_we<='1';end if;
      when FILL =>
        if mem_ready='1' then
          if mem_error='1' then sm_we<='1';
          elsif beat=LINE_WORDS-1 and suppress_fill='0' and invalidate='0' then
            sm_we<='1';sm_data<=line_base(address) or x"00000001";
          end if;
        end if;
      when DOWNSTREAM =>
        if mem_ready='1' and writing='1' and cacheable='1' and hit='1' and
           (mem_error='1' or suppress_fill='1' or invalidate='1') then
          sm_we<='1';
        end if;
      when others => null;
    end case;
  end process;
  -- One write port: the state machine first, the sweep in the other cycles.
  tag_we<=sm_we or sweeping;
  tag_index<=sm_index when sm_we='1' else sweep_index;
  tag_data<=sm_data when sm_we='1' else (others=>'0');
  process(clk) begin
    if rising_edge(clk) then
      if tag_we='1' then tags(tag_index)<=tag_data;end if;
    end if;
  end process;
  process(clk) begin
    if rising_edge(clk) then
      for k in 0 to 3 loop
        if ram_write(k)='1' then data(ram_address)(8*k+7 downto 8*k)<=ram_data(8*k+7 downto 8*k);end if;
      end loop;
      cache_word<=data(ram_address);
    end if;
  end process;
  process(clk)
  begin
    if rising_edge(clk) then
      pre_valid<=ram_hint;pre_index<=word_index(req_hint);
      if resetn='0' then
        state<=IDLE;sweeping<='1';sweep_index<=0;suppress_fill<='0';response_error<='0';pre_valid<='0';
        wc_valid<='0';wc_strb<=(others=>(others=>'0'));wc_idle<=0;
        hit_count<=(others=>'0');miss_count<=(others=>'0');
      else
        if invalidate='1' then sweeping<='1';sweep_index<=0;suppress_fill<='1';
        elsif sweeping='1' and sm_we='0' then
          -- The sweep advances in the cycles where it owns the write port.
          if sweep_index=LINES-1 then sweeping<='0';else sweep_index<=sweep_index+1;end if;
        end if;
        case state is
          when IDLE =>
            if merge='1' then
              wc_valid<='1';wc_base<=line_base(req_addr);wc_idle<=0;
              for k in 0 to 3 loop
                if req_wstrb(k)='1' then
                  wc_data(to_integer(unsigned(req_addr(LINE_BITS+1 downto 2))))(8*k+7 downto 8*k)<=req_wdata(8*k+7 downto 8*k);
                  wc_strb(to_integer(unsigned(req_addr(LINE_BITS+1 downto 2))))(k)<='1';
                end if;
              end loop;
              if request_hit='1' then hit_count<=hit_count+1;else miss_count<=miss_count+1;end if;
            elsif wc_valid='1' and (wc_conflict='1' or
                (req_valid='0' and (wc_full='1' or wc_idle=FLUSH_IDLE-1 or flush_request='1'))) then
              beat<=0;state<=FLUSH;
            elsif wc_valid='1' and req_valid='0' then wc_idle<=wc_idle+1;
            end if;
            -- Requests the buffer does not affect proceed as usual.
            if merge='0' and wc_conflict='0' and req_valid='1' then
            if request_cacheable='1' then
              if request_hit='1' then hit_count<=hit_count+1;else miss_count<=miss_count+1;end if;
            end if;
            if fast_hit='0' then
              address<=req_addr;write_data<=req_wdata;strobe<=req_wstrb;writing<=req_write;
              hit<=request_hit;cacheable<=request_cacheable;
              suppress_fill<=invalidate;response_error<='0';
              if req_write='1' or request_cacheable='0' then state<=DOWNSTREAM;
              elsif request_hit='1' then state<=READ;
              else beat<=0;state<=FILL;end if;
            end if;
          end if;
          when READ =>
            if suppress_fill='1' or invalidate='1' then
              beat<=0;state<=FILL;
            else state<=LOOKUP;end if;
          when LOOKUP => state<=IDLE;
          when FILL => if mem_ready='1' then
            if mem_error='1' then
              response_error<='1';response_data<=mem_rdata;state<=RESPOND;
            else
              if beat=to_integer(unsigned(address(LINE_BITS+1 downto 2))) then response_data<=mem_rdata;end if;
              if beat=LINE_WORDS-1 then
                state<=RESPOND;
              else beat<=beat+1;end if;
            end if;
          end if;
          when DOWNSTREAM => if mem_ready='1' then
            state<=IDLE;
            null; -- a failed or invalidated write-through hit dropped its line (tag port)
          end if;
          when RESPOND => state<=IDLE;
          when FLUSH => if mem_ready='1' then
            if beat=LINE_WORDS-1 then
              wc_valid<='0';wc_strb<=(others=>(others=>'0'));wc_idle<=0;state<=IDLE;
            else beat<=beat+1;end if;
          end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
