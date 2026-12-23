-- SQL 72 (23/12/2026): férias de 25/12/2026 a 17/01/2027 - o app e o robô ficam sem atendimento. Volta em 18/01.
-- Só grava dias na tabela carniel_dias_atendimento. Pode rodar mais de uma vez. Node "Execute a SQL query2".
INSERT INTO carniel_dias_atendimento (data, aberto, motivo)
SELECT d::date, false, 'Férias: voltamos dia 18/01'
  FROM generate_series(date '2026-12-25', date '2027-01-17', interval '1 day') d
ON CONFLICT (data) DO UPDATE SET aberto = false, motivo = EXCLUDED.motivo;

SELECT 'PASSO_72_OK' AS resultado, count(*) AS dias_fechados, min(data) AS de, max(data) AS ate,
       dia_aberto_carniel(date '2027-01-18') AS abre_dia_18
  FROM carniel_dias_atendimento
 WHERE data BETWEEN date '2026-12-25' AND date '2027-01-17' AND NOT aberto;
