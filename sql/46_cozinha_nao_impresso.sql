-- 46: Cozinha mostra também os pedidos ainda não impressos (o app marca NÃO IMPRESSO).
-- Recria só a função de leitura do SQL 45. Pode rodar mais de uma vez.
CREATE OR REPLACE FUNCTION gerencial_cozinha_carniel(p_token text)
RETURNS jsonb LANGUAGE plpgsql AS $fn$
DECLARE
  v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  r jsonb;
BEGIN
  IF gerencial_usuario_carniel(p_token) IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;

  WITH ped AS (
    SELECT p.id, p.numero_preparo AS n, p.data_finalizacao, p.status_impressao, p.tipo_entrega, p.observacao, p.itens_pedido,
           COALESCE(NULLIF(c.nome, ''), '(sem nome)') AS cliente,
           e.pronta_em, e.aviso_status, e.aviso_apos,
           (e.pronta_em IS NOT NULL AND p.reimpressao_em > e.pronta_em) AS alterado
      FROM carniel_pedidos p
      LEFT JOIN carniel_clientes c ON c.id = p.cliente_id
      LEFT JOIN carniel_pedido_etapas e ON e.pedido_id = p.id
     WHERE (p.data_finalizacao AT TIME ZONE 'America/Sao_Paulo')::date = v_hoje
       AND p.status = 'FINALIZADO' AND COALESCE(p.origem, '') <> 'LISTA'
       AND COALESCE(p.status_impressao, '') <> 'CANCELADO'
  ), j AS (
    SELECT ped.*,
           (pronta_em IS NOT NULL AND NOT COALESCE(alterado, false)) AS pronta,
           jsonb_build_object(
             'id', id, 'n', n, 'cliente', cliente,
             'tipo', CASE WHEN upper(tipo_entrega) IN ('ENTREGA', 'RETIRADA') THEN upper(tipo_entrega) END,
             'hora', to_char(data_finalizacao AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
             'pronta_hora', to_char(pronta_em AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
             'alterado', COALESCE(alterado, false),
             'impresso', COALESCE(status_impressao, '') = 'IMPRESSO',
             'aviso', aviso_status,
             'falta', CASE WHEN aviso_status = 'PENDENTE' THEN GREATEST(0, ceil(extract(epoch FROM aviso_apos - now())))::int END,
             'obs', observacao,
             'itens', COALESCE((
                SELECT jsonb_agg(l.txt ORDER BY l.ord) FROM (
                  SELECT min(x.ord) AS ord,
                         CASE WHEN x.kg THEN x.grupo || ': ' || string_agg(x.produto, ', ' ORDER BY x.ord)
                              ELSE string_agg(x.qtd || 'x ' || x.produto || COALESCE(' (' || x.obs || ')', ''), ', ') END AS txt
                    FROM (SELECT t.ord,
                                 COALESCE(t.i->>'tipo_venda', '') = 'KG' AS kg,
                                 COALESCE(NULLIF(t.i->>'grupo', ''), 'Personalizada') AS grupo,
                                 COALESCE(t.i->>'produto', '?') AS produto,
                                 COALESCE(NULLIF(t.i->>'quantidade', ''), '1') AS qtd,
                                 NULLIF(t.i->>'observacao', '') AS obs
                            FROM jsonb_array_elements(CASE WHEN jsonb_typeof(ped.itens_pedido) = 'array' THEN ped.itens_pedido ELSE '[]'::jsonb END)
                                 WITH ORDINALITY t(i, ord)) x
                   GROUP BY x.kg, x.grupo, CASE WHEN x.kg THEN 0 ELSE x.ord END
                ) l), '[]'::jsonb)
           ) AS o
      FROM ped
  )
  SELECT jsonb_build_object(
           'ok', true,
           'hora', to_char(now() AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
           'aviso_ativo', EXISTS (SELECT 1 FROM carniel_config WHERE chave = 'aviso_pronta_ativo' AND valor = '1'),
           'sem_impressao', count(*) FILTER (WHERE NOT pronta AND COALESCE(status_impressao, '') <> 'IMPRESSO'),
           'preparar', COALESCE(jsonb_agg(o ORDER BY data_finalizacao, id) FILTER (WHERE NOT pronta), '[]'::jsonb),
           'prontas', COALESCE(jsonb_agg(o ORDER BY pronta_em DESC, id DESC) FILTER (WHERE pronta), '[]'::jsonb))
    INTO r FROM j;
  RETURN r;
END
$fn$;

SELECT 'OK' AS resultado;
