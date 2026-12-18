-- SQL 63 (18/12/2026): relatório diário passa a mostrar o carrossel de avisos da tela inicial.
-- Nova linha dentro de "📱 App", logo depois de "Aparelhos que abriram":
--   • Carrossel de avisos: *56* aparelhos viram · *1* tocou (1 toque)
-- Só aparece nos dias em que o aviso foi visto. Conta aparelhos (não pessoas), porque quem não fez login não tem cliente.
-- Pode rodar mais de uma vez (trava se já foi aplicado). Rodar no n8n: node "Execute a SQL query2", campo Query. Depois responder "rodei".

DO $$
DECLARE
  v_def  text;
  v_anc  text := $a$|| CASE WHEN (h->>'falhas')::int > 0 THEN$a$;
  v_novo text;
BEGIN
  v_def := pg_get_functiondef('relatorio_dia_carniel(date)'::regprocedure);
  IF position('SQL 63' in v_def) > 0 THEN
    RAISE NOTICE 'SQL 63 ja aplicado';
    RETURN;
  END IF;
  IF (length(v_def) - length(replace(v_def, v_anc, ''))) / length(v_anc) <> 1 THEN
    RAISE EXCEPTION 'ancora nao encontrada exatamente 1 vez em relatorio_dia_carniel';
  END IF;

  v_novo := $n$-- SQL 63 (18/12/2026): carrossel de avisos
    || CASE WHEN (SELECT count(*) FROM carniel_app_eventos e
                   WHERE e.evento = 'anuncio_visto'
                     AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data) > 0
         THEN E'\n• Carrossel de avisos: *'
              || (SELECT count(DISTINCT e.sessao_dev) FROM carniel_app_eventos e
                   WHERE e.evento = 'anuncio_visto'
                     AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data)
              || '* aparelhos viram · *'
              || (SELECT count(DISTINCT e.sessao_dev) FROM carniel_app_eventos e
                   WHERE e.evento = 'anuncio_toque'
                     AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data)
              || '* tocaram ('
              || (SELECT count(*) FROM carniel_app_eventos e
                   WHERE e.evento = 'anuncio_toque'
                     AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data)
              || ' toques no total)'
         ELSE '' END
    $n$ || v_anc;

  EXECUTE replace(v_def, v_anc, v_novo);
END $$;

SELECT 'PASSO_63_OK' AS resultado,
       position('Carrossel de avisos' in (SELECT r.texto FROM relatorio_dia_carniel(CURRENT_DATE) r LIMIT 1)) > 0 AS aparece_no_relatorio,
       position('SQL 63' in pg_get_functiondef('relatorio_dia_carniel(date)'::regprocedure)) > 0 AS versao_gravada;
