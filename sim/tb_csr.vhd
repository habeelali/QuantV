library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.rv32_pkg.all;
entity tb_csr is end;
architecture test of tb_csr is
  signal clk:std_logic:='0';signal resetn,cv,cc,cw,ci,tv,ti,mr,sr,ri,rv,ret,msip,mtip,meip,seip,ip,wp:std_logic:='0';
  signal ca:std_logic_vector(11 downto 0):=(others=>'0');signal cop:std_logic_vector(1 downto 0):="01";
  signal source,cr,tc,tp,tt,rpc,ic,status,satp:word_t:=(others=>'0');
  signal mode:std_logic_vector(1 downto 0);signal events:std_logic_vector(3 downto 0):="0000";
  signal time_value:std_logic_vector(63 downto 0):=x"1234567887654321";
begin
  clk<=not clk after 5 ns;
  dut:entity work.rv32_csr generic map(SV32_SUPPORTED=>true) port map(clk,resetn,cv,cc,cw,ca,cop,source,cr,ci,tv,ti,tc,tp,tt,
    mr,sr,ri,rv,rpc,ret,time_value,events,msip,mtip,meip,seip,ip,wp,ic,mode,status,satp);
  process
    variable checks:natural:=0;
    procedure read_csr(address:natural;value:word_t;illegal:std_logic:='0';writing:std_logic:='0') is
    begin
      wait until falling_edge(clk);cv<='1';cc<='0';cw<=writing;ca<=std_logic_vector(to_unsigned(address,12));
      wait for 1 ns;assert ci=illegal report "CSR permission mismatch "&integer'image(address) severity failure;
      if illegal='0' then assert cr=value report "CSR value mismatch "&integer'image(address)&" got="&to_hstring(cr)&" expected="&to_hstring(value) severity failure;end if;
      checks:=checks+1;wait until falling_edge(clk);cv<='0';cw<='0';
    end;
    procedure write_csr(address:natural;value:word_t;operation:std_logic_vector(1 downto 0):="01") is
    begin
      wait until falling_edge(clk);cv<='1';cc<='1';cw<='1';ca<=std_logic_vector(to_unsigned(address,12));cop<=operation;source<=value;
      wait for 1 ns;assert ci='0' report "valid CSR write rejected "&integer'image(address) severity failure;
      wait until rising_edge(clk);wait until falling_edge(clk);cv<='0';cc<='0';cw<='0';checks:=checks+1;
    end;
    procedure trap(cause:natural;pc,tval,target:word_t;interrupt:std_logic;new_mode:std_logic_vector(1 downto 0)) is
    begin
      wait until falling_edge(clk);tv<='1';ti<=interrupt;tc<=std_logic_vector(to_unsigned(cause,32));tp<=pc;tt<=tval;
      wait for 1 ns;assert rv='1' and rpc=target report "trap target mismatch got="&to_hstring(rpc) severity failure;
      wait until rising_edge(clk);wait until falling_edge(clk);tv<='0';
      assert mode=new_mode report "trap privilege mismatch" severity failure;checks:=checks+1;
    end;
    procedure ret_from_m(pc:word_t;new_mode:std_logic_vector(1 downto 0)) is
    begin
      wait until falling_edge(clk);mr<='1';wait for 1 ns;
      assert ri='0' and rv='1' and rpc=pc report "MRET redirect mismatch" severity failure;
      wait until rising_edge(clk);wait until falling_edge(clk);mr<='0';assert mode=new_mode severity failure;checks:=checks+1;
    end;
    procedure ret_from_s(pc:word_t;new_mode:std_logic_vector(1 downto 0)) is
    begin
      wait until falling_edge(clk);sr<='1';wait for 1 ns;
      assert ri='0' and rv='1' and rpc=pc report "SRET redirect mismatch" severity failure;
      wait until rising_edge(clk);wait until falling_edge(clk);sr<='0';assert mode=new_mode severity failure;checks:=checks+1;
    end;
  begin
    wait until falling_edge(clk);resetn<='1';
    read_csr(16#301#,x"40141100");read_csr(16#f14#,x"00000000");
    read_csr(16#f14#,x"00000000",'1','1');read_csr(16#7ff#,x"00000000",'1');
    write_csr(16#340#,x"12345678");write_csr(16#340#,x"0000000f","10");read_csr(16#340#,x"1234567f");
    write_csr(16#340#,x"00000070","11");read_csr(16#340#,x"1234560f");
    -- Uncommitted requests do not write.
    wait until falling_edge(clk);cv<='1';cc<='0';cw<='1';ca<=x"340";source<=x"ffffffff";cop<="01";
    wait until rising_edge(clk);wait until falling_edge(clk);cv<='0';cw<='0';read_csr(16#340#,x"1234560f");
    write_csr(16#300#,x"00001000");read_csr(16#300#,x"00001800"); -- MPP=2 coerces to M
    write_csr(16#305#,x"00000103");read_csr(16#305#,x"00000100");
    write_csr(16#305#,x"00000101");write_csr(16#105#,x"00000201");
    write_csr(16#302#,x"ffffffff");read_csr(16#302#,x"0000b3ff");
    write_csr(16#302#,x"00002004");write_csr(16#303#,x"ffffffff");read_csr(16#303#,x"00000222");
    write_csr(16#304#,x"ffffffff");read_csr(16#304#,x"00000aaa");
    write_csr(16#300#,x"00000000");meip<='1';mtip<='1';wait for 1 ns;
    assert ip='0' and wp='1' report "global M interrupt mask or WFI wake mismatch" severity failure;
    write_csr(16#300#,x"00000008");wait for 1 ns;assert ip='1' and ic=x"8000000b" severity failure;
    meip<='0';wait for 1 ns;assert ip='1' and ic=x"80000007" severity failure;
    mtip<='0';seip<='1';wait for 1 ns;assert ip='0' report "delegated interrupt enabled in M mode" severity failure;
    -- Do not latch external SEIP when setting another MIP bit.
    write_csr(16#344#,x"00000002","10");seip<='0';read_csr(16#344#,x"00000002");
    write_csr(16#344#,x"00000000");
    trap(7,x"00001003",x"deadbeef",x"0000011c",'1',"11");
    read_csr(16#341#,x"00001000");read_csr(16#342#,x"80000007");read_csr(16#343#,x"deadbeef");
    assert status(12 downto 11)="11" and status(7)='1' and status(3)='0' severity failure;
    -- Counter writes/inhibition, high halves, time read aliases, HPM selector.
    write_csr(16#320#,x"0000007d");write_csr(16#b00#,x"ffffffff");write_csr(16#b80#,x"00000001");
    read_csr(16#c00#,x"ffffffff");read_csr(16#c80#,x"00000001");
    read_csr(16#c01#,x"87654321");read_csr(16#c81#,x"12345678");
    write_csr(16#b02#,x"0000000a");write_csr(16#320#,x"00000079");
    wait until falling_edge(clk);ret<='1';for n in 0 to 2 loop wait until rising_edge(clk);end loop;
    wait until falling_edge(clk);ret<='0';read_csr(16#b02#,x"0000000d");
    write_csr(16#323#,x"00000001");write_csr(16#320#,x"00000075");
    wait until falling_edge(clk);events<="0001";for n in 0 to 1 loop wait until rising_edge(clk);end loop;
    wait until falling_edge(clk);events<="0000";read_csr(16#b03#,x"00000002");
    write_csr(16#323#,x"000000ff");read_csr(16#323#,x"00000000");write_csr(16#320#,x"0000007d");
    -- M -> U with access gates; illegal instruction delegates into S.
    write_csr(16#341#,x"00004003");write_csr(16#300#,x"00020082");
    ret_from_m(x"00004000","00");assert status(17)='0' and status(3)='1' severity failure;
    read_csr(16#300#,x"00000000",'1');read_csr(16#c00#,x"00000000",'1');
    trap(2,x"00004004",x"ffffffff",x"00000200",'0',"01");
    read_csr(16#141#,x"00004004");read_csr(16#142#,x"00000002");read_csr(16#143#,x"ffffffff");
    assert status(8)='0' and status(5)='1' and status(1)='0' severity failure;
    read_csr(16#300#,x"00000000",'1');
    read_csr(16#c00#,x"00000000",'1');
    ret_from_s(x"00004004","00");
    -- A delegated external interrupt from U vectors through stvec.
    seip<='1';wait for 1 ns;assert ip='1' and ic=x"80000009" severity failure;
    trap(9,x"00004008",x"00000000",x"00000224",'1',"01");seip<='0';
    -- S trap stays in S with SPP=1; SRET preserves that origin.
    trap(13,x"00005004",x"80001000",x"00000200",'0',"01");assert status(8)='1' severity failure;
    ret_from_s(x"00005004","01");
    -- S ECALL is not delegated by this mask: M gains control.
    trap(9,x"00005008",x"00000000",x"00000100",'0',"11");
    write_csr(16#306#,x"0000007f");write_csr(16#106#,x"0000007f");
    write_csr(16#300#,x"00520880"); -- MPP=S, TVM/TSR/MPRV set
    write_csr(16#341#,x"00006000");ret_from_m(x"00006000","01");
    read_csr(16#180#,x"00000000",'1'); -- TVM denies SATP access in S
    wait until falling_edge(clk);sr<='1';wait for 1 ns;assert ri='1' and rv='0' severity failure;
    wait until rising_edge(clk);wait until falling_edge(clk);sr<='0';assert mode="01" severity failure;
    read_csr(16#c01#,x"87654321");
    trap(9,x"00006004",x"00000000",x"00000100",'0',"11");
    write_csr(16#180#,x"81234567");read_csr(16#180#,x"81234567");
    -- A machine-origin exception never delegates, even with medeleg set.
    trap(2,x"00007000",x"00000000",x"00000100",'0',"11");
    write_csr(16#3b0#,x"00000400");write_csr(16#3b1#,x"00000800");
    write_csr(16#3a0#,x"00008900"); -- locked TOR entry 1 also locks entry 0's address
    write_csr(16#3b0#,x"00000500");read_csr(16#3b0#,x"00000400");
    write_csr(16#3b1#,x"00000900");read_csr(16#3b1#,x"00000800");
    write_csr(16#3a0#,x"00000000");read_csr(16#3a0#,x"00008900");
    write_csr(16#3a0#,x"00008992");read_csr(16#3a0#,x"00008990"); -- reserved R=0,W=1 -> W=0
    write_csr(16#3b8#,x"ffffffff");read_csr(16#3b8#,x"00000000");
    read_csr(16#3a2#,x"00000000");
    write_csr(16#310#,x"ffffffff");read_csr(16#310#,x"00000000");
    for n in 7 to 31 loop
      write_csr(16#320#+n,x"ffffffff");read_csr(16#320#+n,x"00000000");
      write_csr(16#b00#+n,x"ffffffff");read_csr(16#b00#+n,x"00000000");
      write_csr(16#b80#+n,x"ffffffff");read_csr(16#b80#+n,x"00000000");
      read_csr(16#c00#+n,x"00000000");read_csr(16#c80#+n,x"00000000");
      read_csr(16#c00#+n,x"00000000",'1','1');
    end loop;
    report "CSR_PASS checks="&integer'image(checks);finish;
  end process;
end architecture;
