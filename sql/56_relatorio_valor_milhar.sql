-- 56 — Relatório diário: valor do app com ponto de milhar (R$ 1.453)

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
