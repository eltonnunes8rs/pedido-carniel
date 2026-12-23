-- SQL 71 (23/12/2026): pedido de RETIRADA aparece em "Para sair" para receber o aviso PODE VIR BUSCAR.
--  1) Lista: RETIRADA ainda não chamada fica em Para sair; a aba Retirada mostra só os já chamados. Motoboy não vê retirada.
--  2) Ação "buscar": passa a aceitar pedido de RETIRADA.
-- Pode rodar mais de uma vez. Node "Execute a SQL query2", campo Query. Depois responder "rodei".

DO $$
DECLARE
  d text;
  a text[];
  x text;
  l1 text := $q$ AND upper(COALESCE(tipo_entrega, '')) <> 'RETIRADA'), '[]'$q$;
  l2 text := $q$(chamado_em IS NOT NULL OR (pronta AND upper(COALESCE(tipo_entrega, '')) = 'RETIRADA'))$q$;
  l3 text := $q$r := jsonb_set(r, '{retirada}', '[]'::jsonb);$q$;
  c1 text := $q$(v_tipo IN ('ENTREGA', 'RETIRADA') OR et.chamado_em IS NOT NULL)$q$;
BEGIN
  -- ===== lista =====
  d := pg_get_functiondef('gerencial_cozinha_carniel(text)'::regprocedure);
  IF position('SQL 71' in d) > 0 THEN
    RAISE NOTICE 'gerencial_cozinha_carniel: SQL 71 ja aplicado';
  ELSE
    a := ARRAY[l1, l2, l3];
    FOREACH x IN ARRAY a LOOP
      IF (length(d) - length(replace(d, x, ''))) / length(x) <> 1 THEN RAISE EXCEPTION 'gerencial_cozinha_carniel: ancora nao encontrada 1 vez: %', x; END IF;
    END LOOP;
    d := replace(d, l1, $q$), '[]'$q$);
    d := replace(d, l2, 'chamado_em IS NOT NULL');
    d := replace(d, l3, l3 || $q$
    r := jsonb_set(r, '{para_sair}', COALESCE((SELECT jsonb_agg(e.v ORDER BY e.n) FROM jsonb_array_elements(r->'para_sair') WITH ORDINALITY AS e(v, n) WHERE e.v->>'tipo' IS DISTINCT FROM 'RETIRADA'), '[]'::jsonb));$q$);
    d := regexp_replace(d, 'DECLARE', E'-- SQL 71 (23/12/2026): RETIRADA entra em Para sair ate ser chamada\nDECLARE');
    EXECUTE d;
  END IF;

  -- ===== ação =====
  d := pg_get_functiondef('gerencial_cozinha_acao_carniel(text,text,integer,boolean)'::regprocedure);
  IF position('SQL 71' in d) > 0 THEN
    RAISE NOTICE 'gerencial_cozinha_acao_carniel: SQL 71 ja aplicado';
  ELSE
    IF (length(d) - length(replace(d, c1, ''))) / length(c1) <> 1 THEN RAISE EXCEPTION 'gerencial_cozinha_acao_carniel: ancora nao encontrada 1 vez'; END IF;
    d := replace(d, c1, $q$(v_tipo = 'ENTREGA' OR et.chamado_em IS NOT NULL)$q$);
    d := regexp_replace(d, 'DECLARE', E'-- SQL 71 (23/12/2026): PODE VIR BUSCAR aceita pedido de RETIRADA\nDECLARE');
    EXECUTE d;
  END IF;
END $$;

SELECT 'PASSO_71_OK' AS resultado,
  position('SQL 71' in pg_get_functiondef('gerencial_cozinha_carniel(text)'::regprocedure)) > 0 AS lista_ok,
  position('SQL 71' in pg_get_functiondef('gerencial_cozinha_acao_carniel(text,text,integer,boolean)'::regprocedure)) > 0 AS acao_ok;
