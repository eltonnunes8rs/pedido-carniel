-- SQL 67 (21/12/2026): apaga as 2 anotações de teste do Elton (ids 1 e 4). As da Tamiris (2 e 3) ficam.
-- Só apaga se ainda forem do "Elton Nunes". Node "Execute a SQL query2", campo Query. Depois responder "rodei".
DELETE FROM carniel_anotacoes WHERE id IN (1, 4) AND criado_por = 'Elton Nunes';

SELECT 'PASSO_67_OK' AS resultado,
  (SELECT count(*) FROM carniel_anotacoes WHERE criado_por = 'Elton Nunes') AS do_elton_restantes,
  (SELECT count(*) FROM carniel_anotacoes) AS total;
