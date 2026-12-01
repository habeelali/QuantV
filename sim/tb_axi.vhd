entity tb_axi is end entity;
architecture test of tb_axi is
begin
  suite:entity work.tb_core generic map(BUS_AXI=>true);
end architecture;
