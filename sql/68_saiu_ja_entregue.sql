-- SQL 68 (22/12/2026): SAIU já dá baixa como entregue e grava QUEM clicou.
--  1) carniel_pedido_etapas ganha saiu_por (nome de quem tocou em SAIU).
--  2) gerencial_cozinha_acao_carniel: ao marcar SAIU grava saiu_em, saiu_por, entregue_em e entregue_por (mesma hora).
--     "Voltar" num pedido assim desfaz tudo de uma vez. Pedidos antigos e a Retirada não mudam.
--  3) gerencial_cozinha_carniel: a lista passa a devolver saiu_por e entregue_por.
-- Pode rodar mais de uma vez. Node "Execute a SQL query2", campo Query. Depois responder "rodei".

ALTER TABLE carniel_pedido_etapas ADD COLUMN IF NOT EXISTS saiu_por text;

DO $$
DECLARE
  d text;
  n integer;
  a1 text := E'SET saiu_em    = CASE WHEN p_acao = ''saiu'' THEN now() END,';
  a2 text := E'IF p_acao = ''voltar'' THEN\n    IF et.entregue_em IS NOT NULL THEN';
  l1 text := 'e.saiu_em, e.chamado_em, e.entregue_em, e.aviso2_status, e.aviso2_tipo,';
  l2 text := '''saiu_hora'', to_char(saiu_em';
BEGIN
  -- ===== ação (saiu / entregue / voltar) =====
  d := pg_get_functiondef('gerencial_cozinha_acao_carniel(text,text,integer,boolean)'::regprocedure);
  IF position('SQL 68' in d) > 0 THEN
    RAISE NOTICE 'gerencial_cozinha_acao_carniel: SQL 68 ja aplicado';
  ELSE
    FOREACH n IN ARRAY ARRAY[(length(d) - length(replace(d, a1, ''))) / length(a1), (length(d) - length(replace(d, a2, ''))) / length(a2)] LOOP
      IF n <> 1 THEN RAISE EXCEPTION 'gerencial_cozinha_acao_carniel: ancora nao encontrada 1 vez'; END IF;
    END LOOP;
    d := replace(d, a1,
      E'SET saiu_em    = CASE WHEN p_acao = ''saiu'' THEN now() END,\n'
      || E'           saiu_por   = CASE WHEN p_acao = ''saiu'' THEN v_nome END,\n'
      || E'           entregue_em  = CASE WHEN p_acao = ''saiu'' THEN now() END,\n'
      || E'           entregue_por = CASE WHEN p_acao = ''saiu'' THEN v_nome END,');
    d := replace(d, a2,
      E'IF p_acao = ''voltar'' THEN\n'
      || E'    -- SQL 68: SAIU já deu baixa como entregue (mesma hora): voltar desfaz os dois\n'
      || E'    IF et.saiu_em IS NOT NULL AND et.saiu_por IS NOT NULL AND et.entregue_em IS NOT DISTINCT FROM et.saiu_em THEN\n'
      || E'      UPDATE carniel_pedido_etapas\n'
      || E'         SET saiu_em = NULL, saiu_por = NULL, entregue_em = NULL, entregue_por = NULL,\n'
      || E'             aviso2_status = CASE WHEN aviso2_status = ''PENDENTE'' THEN ''CANCELADO'' ELSE aviso2_status END\n'
      || E'       WHERE pedido_id = p_pedido_id;\n'
      || E'      RETURN jsonb_build_object(''ok'', true, ''ja_avisado'', COALESCE(et.aviso2_status IN (''ENVIANDO'', ''ENVIADO''), false));\n'
      || E'    END IF;\n'
      || E'    IF et.entregue_em IS NOT NULL THEN');
    d := regexp_replace(d, 'DECLARE', E'-- SQL 68 (22/12/2026): SAIU grava saiu_por e já dá baixa como entregue\nDECLARE');
    EXECUTE d;
  END IF;

  -- ===== lista =====
  d := pg_get_functiondef('gerencial_cozinha_carniel(text)'::regprocedure);
  IF position('SQL 68' in d) > 0 THEN
    RAISE NOTICE 'gerencial_cozinha_carniel: SQL 68 ja aplicado';
  ELSE
    FOREACH n IN ARRAY ARRAY[(length(d) - length(replace(d, l1, ''))) / length(l1), (length(d) - length(replace(d, l2, ''))) / length(l2)] LOOP
      IF n <> 1 THEN RAISE EXCEPTION 'gerencial_cozinha_carniel: ancora nao encontrada 1 vez'; END IF;
    END LOOP;
    d := replace(d, l1, 'e.saiu_em, e.saiu_por, e.chamado_em, e.entregue_em, e.entregue_por, e.aviso2_status, e.aviso2_tipo,');
    d := replace(d, l2, '''saiu_por'', saiu_por, ''entregue_por'', entregue_por, ''saiu_hora'', to_char(saiu_em');
    d := regexp_replace(d, 'DECLARE', E'-- SQL 68 (22/12/2026): lista devolve saiu_por e entregue_por\nDECLARE');
    EXECUTE d;
  END IF;
END $$;

SELECT 'PASSO_68_OK' AS resultado,
  EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'carniel_pedido_etapas' AND column_name = 'saiu_por') AS coluna_ok,
  position('SQL 68' in pg_get_functiondef('gerencial_cozinha_acao_carniel(text,text,integer,boolean)'::regprocedure)) > 0 AS acao_ok,
  position('SQL 68' in pg_get_functiondef('gerencial_cozinha_carniel(text)'::regprocedure)) > 0 AS lista_ok;
