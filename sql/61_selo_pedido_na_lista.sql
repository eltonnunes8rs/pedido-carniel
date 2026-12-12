-- SQL 61: a lista de atendimentos passa a devolver, para cada conversa, os números dos pedidos de HOJE
-- (campo "pedidos", ex.: [11, 14]). Pedido cancelado não conta. Só muda uma linha da função.
-- Pode rodar mais de uma vez. Rodar no n8n: node "Execute a SQL query2", campo Query. Depois responder "rodei".

DO $do$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p WHERE p.proname = 'gerencial_atendimentos_carniel';
  IF d IS NULL THEN RAISE EXCEPTION 'função da lista não encontrada'; END IF;
  IF position('SQL 61' IN d) = 0 THEN
    d := replace(d,
      $a$THEN (SELECT cp.nome_push FROM carniel_contato_push cp WHERE cp.tel8 = l.tel8) END,$a$,
      $a$THEN (SELECT cp.nome_push FROM carniel_contato_push cp WHERE cp.tel8 = l.tel8) END,
                       'pedidos', (SELECT jsonb_agg(pd.numero_preparo ORDER BY pd.numero_preparo)  -- SQL 61: pedidos de hoje
                                     FROM carniel_pedidos pd
                                    WHERE pd.status <> 'CANCELADO' AND pd.numero_preparo IS NOT NULL
                                      AND pd.data_pedido >= (now() AT TIME ZONE 'America/Sao_Paulo')::date
                                      AND pd.cliente_id IN (SELECT cc.id FROM carniel_clientes cc
                                                             WHERE right(regexp_replace(COALESCE(cc.telefone_whatsapp,''),'\D','','g'),8) = l.tel8)),$a$);
    IF position('SQL 61' IN d) = 0 THEN RAISE EXCEPTION 'trecho da lista não encontrado'; END IF;
    EXECUTE d;
  END IF;
END $do$;

SELECT 'PASSO_61_OK' AS resultado,
       position('SQL 61' IN pg_get_functiondef('gerencial_atendimentos_carniel(text,integer,text)'::regprocedure)) > 0 AS lista_ok;
