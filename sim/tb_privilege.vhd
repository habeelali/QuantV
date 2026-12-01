entity tb_privilege is end entity;
architecture test of tb_privilege is
begin
  suite:entity work.tb_core generic map(BUS_AXI=>true,USE_CACHE=>true,PRIVILEGE=>true,SELF_CHECK=>true);
end architecture;

entity tb_privilege_mmu is end entity;
architecture test of tb_privilege_mmu is
begin
  suite:entity work.tb_core generic map(BUS_AXI=>true,USE_CACHE=>true,PRIVILEGE=>true,SELF_CHECK=>true,VIRTUAL_MEMORY=>true);
end architecture;
