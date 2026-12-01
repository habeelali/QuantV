entity tb_cached is end entity;
architecture test of tb_cached is
begin
  suite:entity work.tb_core generic map(USE_CACHE=>true);
end architecture;

entity tb_axi_cached is end entity;
architecture test of tb_axi_cached is
begin
  suite:entity work.tb_core generic map(USE_CACHE=>true,BUS_AXI=>true);
end architecture;
