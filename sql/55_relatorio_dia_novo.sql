-- 55 — Relatório diário (14h) novo: foco no sistema/app, sem blocos do bot.
-- Só funções; sem tabelas novas. Vale a partir do próximo relatório.

CREATE OR REPLACE FUNCTION relatorio_dia_nums_carniel(p_data date)
RETURNS jsonb
LANGUAGE plpgsql
AS $f$
DECLARE
  v jsonb;
  v_erros integer;
BEGIN
  WITH p AS (
    SELECT * FROM carniel_pedidos x
    WHERE x.data_pedido >= p_data AND x.data_pedido < p_data + 1
      AND x.cliente_id <> 62
  ), ok AS (SELECT * FROM p WHERE status <> 'CANCELADO'),
  et AS (
    SELECT
      count(*) FILTER (WHERE (e.pronta_em  AT TIME ZONE 'America/Sao_Paulo')::date = p_data) prontos,
      count(*) FILTER (WHERE (e.saiu_em    AT TIME ZONE 'America/Sao_Paulo')::date = p_data) sairam,
      count(*) FILTER (WHERE (e.chamado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data) buscar,
      count(*) FILTER (WHERE (e.entregue_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data) entregues
    FROM carniel_pedido_etapas e
    JOIN carniel_pedidos x ON x.id = e.pedido_id AND x.cliente_id <> 62
  ), esc AS (
    SELECT DISTINCT ON (l.tel8) l.tel8
    FROM carniel_conversa_log l
    WHERE l.direcao = 'CLIENTE' AND l.criado_em >= p_data AND l.criado_em < p_data + 1
      AND l.telefone NOT LIKE '%@g.us' AND l.tel8 <> '84090805'
      AND NOT (l.cliente_id IS NOT NULL AND eh_equipe_carniel(l.cliente_id))
  ), zap AS (
    SELECT g.tel8 FROM carniel_conversa_gerente g
    WHERE g.origem = 'GERENTE' AND g.criado_em >= p_data::timestamp AT TIME ZONE 'America/Sao_Paulo'
      AND g.criado_em < (p_data + 1)::timestamp AT TIME ZONE 'America/Sao_Paulo'
  ), apx AS (
    SELECT r.tel8 FROM carniel_app_respostas r
    WHERE r.tel8 <> 'ROBO' AND r.criado_em >= p_data::timestamp AT TIME ZONE 'America/Sao_Paulo'
      AND r.criado_em < (p_data + 1)::timestamp AT TIME ZONE 'America/Sao_Paulo'
  )
  SELECT jsonb_build_object(
    'total',      (SELECT count(*) FROM ok),
    'app',        (SELECT count(*) FROM ok WHERE origem = 'APP'),
    'valor_app',  (SELECT COALESCE(sum(valor_total), 0) FROM ok WHERE origem = 'APP'),
    'lote',       (SELECT count(*) FROM ok WHERE origem = 'LOTE'),
    'fixo',       (SELECT count(*) FROM ok WHERE origem = 'FIXO'),
    'admin',      (SELECT count(*) FROM ok WHERE origem = 'ADMIN'),
    'entrega',    (SELECT count(*) FROM ok WHERE tipo_entrega = 'ENTREGA'),
    'retirada',   (SELECT count(*) FROM ok WHERE tipo_entrega = 'RETIRADA'),
    'convenio',   (SELECT count(*) FROM ok WHERE forma_pagamento = 'CONVENIO'),
    'pix',        (SELECT count(*) FROM ok WHERE forma_pagamento = 'PIX'),
    'dinheiro',   (SELECT count(*) FROM ok WHERE forma_pagamento = 'DINHEIRO'),
    'cartao',     (SELECT count(*) FROM ok WHERE forma_pagamento = 'CARTAO'),
    'cancelados', (SELECT count(*) FROM p WHERE status = 'CANCELADO'),
    'nao_impressos', (SELECT count(*) FROM ok WHERE status_impressao IS DISTINCT FROM 'IMPRESSO'),
    'frete_combinar', (SELECT count(*) FROM ok WHERE taxa_a_combinar IS TRUE),
    'pers_sem_valor', (SELECT count(*) FROM ok WHERE valor_personalizada IS NULL
                         AND itens_pedido::text LIKE '%"grupo": "Personalizada"%'),
    'prontos',    (SELECT prontos FROM et),
    'sairam',     (SELECT sairam FROM et),
    'buscar',     (SELECT buscar FROM et),
    'entregues',  (SELECT entregues FROM et),
    'novos_app',  (SELECT count(*) FROM (SELECT q.cliente_id FROM carniel_pedidos q
                      WHERE q.origem = 'APP' AND q.status <> 'CANCELADO' AND q.cliente_id <> 62
                      GROUP BY q.cliente_id HAVING min(q.data_pedido)::date = p_data) nn),
    'abriram',    (SELECT count(DISTINCT e.sessao_dev) FROM carniel_app_eventos e
                    WHERE e.evento = 'abriu' AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data),
    'carrinho',   (SELECT count(DISTINCT e.sessao_dev) FROM carniel_app_eventos e
                    WHERE e.evento = 'item_add' AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data),
    'instalaram', (SELECT count(DISTINCT e.sessao_dev) FROM carniel_app_eventos e
                    WHERE e.evento = 'app_instalado' AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data),
    'falhas',     (SELECT count(*) FROM carniel_app_eventos e
                    WHERE e.evento IN ('erro_pedido','falha_cardapio') AND (e.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data),
    'escreveram', (SELECT count(*) FROM esc),
    'audios',     (SELECT count(*) FROM carniel_conversa_log l
                    WHERE l.direcao = 'CLIENTE' AND l.tipo IN ('audioMessage', 'pttMessage')
                      AND l.criado_em >= p_data AND l.criado_em < p_data + 1
                      AND l.telefone NOT LIKE '%@g.us' AND l.tel8 <> '84090805'
                      AND NOT (l.cliente_id IS NOT NULL AND eh_equipe_carniel(l.cliente_id))),
    'resp_clientes', (SELECT count(DISTINCT tel8) FROM (SELECT tel8 FROM zap UNION ALL SELECT tel8 FROM apx) u),
    'resp_zap',   (SELECT count(*) FROM zap),
    'resp_app',   (SELECT count(*) FROM apx),
    'alertas',    (SELECT count(*) FROM carniel_alerta_sem_resposta a
                    WHERE a.criado_em >= p_data AND a.criado_em < p_data + 1),
    'teste_elton',(SELECT count(*) FROM carniel_conversa_log l
                    WHERE l.direcao = 'CLIENTE' AND l.tel8 = '84090805'
                      AND l.criado_em >= p_data AND l.criado_em < p_data + 1),
    'pesq_env',   (SELECT count(*) FROM carniel_app_pesquisa s
                    WHERE (s.enviado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data),
    'pesq_resp',  (SELECT count(*) FROM carniel_app_pesquisa s
                    WHERE (s.enviado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data
                      AND s.respondido_em IS NOT NULL),
    'pesq_facil', (SELECT round(avg(s.q_facil)::numeric, 1) FROM carniel_app_pesquisa s
                    WHERE (s.enviado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data
                      AND s.respondido_em IS NOT NULL),
    'pesq_claro', (SELECT round(avg(s.q_claro)::numeric, 1) FROM carniel_app_pesquisa s
                    WHERE (s.enviado_em AT TIME ZONE 'America/Sao_Paulo')::date = p_data
                      AND s.respondido_em IS NOT NULL)
  ) INTO v;

  BEGIN
    SELECT count(*) INTO v_erros
    FROM boldsquid.execution_entity e
    WHERE e.status = 'error'
      AND e."startedAt" >= p_data AND e."startedAt" < p_data + 1
      AND e."workflowId" IN ('FI0WPuLgUkRbHIbG','4r3qgyC0NbbjYuEx','MTN2p2AoU9JZf3qm');
    v := v || jsonb_build_object('erros_n8n', v_erros);
  EXCEPTION WHEN OTHERS THEN
    v := v || jsonb_build_object('erros_n8n', NULL);
  END;
  RETURN v;
END;
$f$;

CREATE OR REPLACE FUNCTION relatorio_dia_carniel(p_data date DEFAULT CURRENT_DATE)
RETURNS TABLE(destino text, texto text)
LANGUAGE plpgsql
AS $f$
DECLARE
  v_dias text[] := ARRAY['dom','seg','ter','qua','qui','sex','sáb'];
  v_dest text;
  v_ant  date;
  h jsonb;
  o jsonb;
  t text;
  pa text;
BEGIN
  SELECT valor INTO v_dest FROM carniel_config WHERE chave = 'whatsapp_alertas';

  -- dia de referência = último dia anterior com atendimento
  SELECT max((l.criado_em)::date) INTO v_ant
  FROM carniel_conversa_log l
  WHERE l.criado_em < p_data AND l.direcao = 'CLIENTE';

  h := relatorio_dia_nums_carniel(p_data);
  o := CASE WHEN v_ant IS NULL THEN NULL ELSE relatorio_dia_nums_carniel(v_ant) END;

  -- comparação entre parênteses: (x) com o número do dia anterior
  -- uso inline: COALESCE(' (' || (o->>'k') || ')', '')

  pa := CASE WHEN (h->>'total')::int > 0
             THEN round(100.0 * (h->>'app')::int / (h->>'total')::int)::text || '%' ELSE '—' END;

  t := '📊 *Relatório do dia — ' || to_char(p_data, 'DD/MM') || ' (' || v_dias[extract(dow FROM p_data)::int + 1] || ')*'
    || E'\n_(entre parênteses: ' || COALESCE(to_char(v_ant, 'DD/MM'), 'sem dia anterior') || ')_'

    || E'\n\n🧾 *Pedidos*'
    || E'\n• Total: *' || (h->>'total') || '*' || COALESCE(' (' || (o->>'total') || ')', '')
    || E'\n• Pelo app: *' || (h->>'app') || '* = ' || pa
         || ' · R$ ' || replace(to_char(round((h->>'valor_app')::numeric), 'FM999,999,990'), ',', '.')
         || COALESCE(' (' || (o->>'app') || ')', '')
    || E'\n• Lançados pela equipe: *' || ((h->>'lote')::int + (h->>'fixo')::int + (h->>'admin')::int) || '*'
         || ' → Lote ' || (h->>'lote') || ' · Fixos ' || (h->>'fixo') || ' · Admin ' || (h->>'admin')
         || COALESCE(' (' || ((o->>'lote')::int + (o->>'fixo')::int + (o->>'admin')::int) || ')', '')
    || E'\n• Entrega ' || (h->>'entrega') || ' · Retirada ' || (h->>'retirada')
    || E'\n• Pagamento: Convênio ' || (h->>'convenio') || ' · Pix ' || (h->>'pix')
         || ' · Dinheiro ' || (h->>'dinheiro') || ' · Cartão ' || (h->>'cartao')
    || E'\n• Cancelados: ' || (h->>'cancelados') || COALESCE(' (' || (o->>'cancelados') || ')', '')

    || E'\n\n🍳 *Cozinha e entregas (marcados no app)*'
    || E'\n• Prontos: *' || (h->>'prontos') || '* de ' || (h->>'total') || COALESCE(' (' || (o->>'prontos') || ')', '')
    || E'\n• Saíram para entrega: *' || (h->>'sairam') || '* de ' || (h->>'entrega') || COALESCE(' (' || (o->>'sairam') || ')', '')
    || E'\n• Pode vir buscar: *' || (h->>'buscar') || '* de ' || (h->>'retirada') || COALESCE(' (' || (o->>'buscar') || ')', '')
    || E'\n• Entregues ou retirados: *' || (h->>'entregues') || '*' || COALESCE(' (' || (o->>'entregues') || ')', '')

    || E'\n\n📱 *App*'
    || E'\n• Clientes novos: *' || (h->>'novos_app') || '*' || COALESCE(' (' || (o->>'novos_app') || ')', '')
    || E'\n• Aparelhos que abriram: *' || (h->>'abriram') || '* · com item no carrinho: ' || (h->>'carrinho')
         || ' · instalaram: ' || (h->>'instalaram') || COALESCE(' (abriram ' || (o->>'abriram') || ')', '')
    || CASE WHEN (h->>'falhas')::int > 0 THEN E'\n• ⚠️ Falhas registradas: *' || (h->>'falhas') || '*' ELSE '' END

    || CASE WHEN (h->>'nao_impressos')::int + (h->>'frete_combinar')::int + (h->>'pers_sem_valor')::int > 0
         THEN E'\n\n⚠️ *Conferir antes do acerto*'
           || CASE WHEN (h->>'nao_impressos')::int > 0 THEN E'\n• Pedidos não impressos: *' || (h->>'nao_impressos') || '*' ELSE '' END
           || CASE WHEN (h->>'frete_combinar')::int > 0 THEN E'\n• Frete a combinar: *' || (h->>'frete_combinar') || '*' ELSE '' END
           || CASE WHEN (h->>'pers_sem_valor')::int > 0 THEN E'\n• Personalizada sem valor (pesagem a calcular): *' || (h->>'pers_sem_valor') || '*' ELSE '' END
         ELSE '' END

    || E'\n\n💬 *Atendimento*'
    || E'\n• Clientes que escreveram: *' || (h->>'escreveram') || '*' || COALESCE(' (' || (o->>'escreveram') || ')', '')
         || ' · áudios: ' || (h->>'audios')
    || E'\n• Equipe respondeu: *' || (h->>'resp_clientes') || '* clientes (' || ((h->>'resp_zap')::int + (h->>'resp_app')::int) || ' mensagens)'
         || E'\n   → pelo WhatsApp: *' || (h->>'resp_zap') || '*' || COALESCE(' (' || (o->>'resp_zap') || ')', '')
         || ' · pelo app: *' || (h->>'resp_app') || '*' || COALESCE(' (' || (o->>'resp_app') || ')', '')
    || E'\n• Avisos "cliente sem resposta": ' || (h->>'alertas') || COALESCE(' (' || (o->>'alertas') || ')', '');

  -- pesquisa: enviada ontem (último dia com atendimento antes de hoje), respostas até agora
  IF v_ant IS NOT NULL THEN
    o := relatorio_dia_nums_carniel(v_ant);
    t := t || E'\n\n📝 *Pesquisa (enviada ' || to_char(v_ant, 'DD/MM') || ')*'
      || E'\n• Enviadas: ' || (o->>'pesq_env') || ' · respondidas: *' || (o->>'pesq_resp') || '*'
      || CASE WHEN (o->>'pesq_resp')::int > 0
           THEN E'\n• Notas (1 a 3): fácil ' || replace(COALESCE(o->>'pesq_facil', '—'), '.', ',')
                || ' · claro ' || replace(COALESCE(o->>'pesq_claro', '—'), '.', ',')
           ELSE '' END;
  END IF;

  t := t || E'\n\n⚙️ *Sistema*'
    || E'\n• Erros no n8n: *' || COALESCE(h->>'erros_n8n', 'sem acesso') || '*'
    || CASE WHEN (h->>'teste_elton')::int > 0 THEN E'\n• 🧪 Testes do Elton: ' || (h->>'teste_elton') || ' mensagens (fora das contas)' ELSE '' END;

  destino := v_dest;
  texto := t;
  RETURN NEXT;
END;
$f$;
