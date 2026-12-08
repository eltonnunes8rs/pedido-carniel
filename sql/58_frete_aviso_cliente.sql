-- 58 — Aviso automático ao cliente quando a equipe define o frete ("frete 36 2").
-- Fila própria (carniel_frete_aviso) + função que o n8n consulta. Pix: leva a chave; convênio/dinheiro/cartão: só frete e total.

CREATE TABLE IF NOT EXISTS carniel_frete_aviso (
  id          bigserial PRIMARY KEY,
  pedido_id   integer NOT NULL,
  telefone    text NOT NULL,
  texto       text NOT NULL,
  status      text NOT NULL DEFAULT 'PENDENTE',   -- PENDENTE, ENVIANDO, ENVIADO, ERRO, EXPIRADO
  criado_em   timestamptz NOT NULL DEFAULT now(),
  enviado_em  timestamptz,
  erro        text
);

CREATE OR REPLACE FUNCTION frete_aviso_pegar_carniel()
RETURNS TABLE(r_id bigint, r_telefone text, r_texto text)
LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE carniel_frete_aviso SET status = 'EXPIRADO'
   WHERE status IN ('PENDENTE', 'ENVIANDO') AND criado_em < now() - interval '30 minutes';
  RETURN QUERY
  WITH peg AS (
    UPDATE carniel_frete_aviso a SET status = 'ENVIANDO'
     WHERE a.status = 'PENDENTE'
    RETURNING a.id, a.telefone, a.texto
  )
  SELECT peg.id, peg.telefone, peg.texto FROM peg ORDER BY peg.id;
END;
$f$;

CREATE OR REPLACE FUNCTION frete_aviso_confirmar_carniel(p_id bigint, p_ok boolean, p_erro text DEFAULT NULL)
RETURNS void
LANGUAGE sql AS $f$
  UPDATE carniel_frete_aviso
     SET status = CASE WHEN p_ok THEN 'ENVIADO' ELSE 'ERRO' END,
         enviado_em = CASE WHEN p_ok THEN now() END,
         erro = NULLIF(left(COALESCE(p_erro, ''), 300), '')
   WHERE id = p_id AND status = 'ENVIANDO';
$f$;

CREATE OR REPLACE FUNCTION frete_comando_carniel(p_remetente text, p_numero integer, p_valor numeric)
RETURNS TABLE(texto text)
LANGUAGE plpgsql AS $f$
DECLARE
  v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  p record;
  v_novo numeric;
  v_pesar boolean;
  v_tel text;
  v_msg text;
  v_fmt text := 'FM999990.00';
BEGIN
  IF NOT EXISTS (SELECT 1 FROM carniel_usuarios u
                  WHERE u.ativo AND chave_telefone_carniel(u.telefone_whatsapp) = chave_telefone_carniel(p_remetente)) THEN
    RETURN QUERY SELECT '🔒 Só a *equipe* define o frete.'::text; RETURN;
  END IF;
  IF p_numero IS NULL OR p_valor IS NULL OR p_valor < 0 OR p_valor > 500 THEN
    RETURN QUERY SELECT 'Use assim: *frete 5 8* (pedido nº 5, frete de R$ 8).'::text; RETURN;
  END IF;
  SELECT ped.id, ped.taxa_a_combinar, ped.taxa_entrega, ped.valor_total, ped.tipo_entrega, ped.valor_personalizada,
         ped.itens_pedido, ped.forma_pagamento,
         c.nome AS cli_nome, c.telefone_whatsapp AS cli_tel
    INTO p
    FROM carniel_pedidos ped LEFT JOIN carniel_clientes c ON c.id = ped.cliente_id
   WHERE ped.numero_preparo = p_numero
     AND (ped.data_finalizacao AT TIME ZONE 'America/Sao_Paulo')::date = v_hoje
   ORDER BY ped.id DESC LIMIT 1;
  IF NOT FOUND THEN
    RETURN QUERY SELECT ('⚠️ Não achei o pedido nº ' || p_numero || ' de hoje.')::text; RETURN;
  END IF;
  IF p.tipo_entrega IS DISTINCT FROM 'ENTREGA' THEN
    RETURN QUERY SELECT ('⚠️ O pedido nº ' || p_numero || ' é retirada, não tem frete.')::text; RETURN;
  END IF;
  IF NOT COALESCE(p.taxa_a_combinar, false) THEN
    RETURN QUERY SELECT ('⚠️ O pedido nº ' || p_numero || ' não está com frete a combinar (taxa de R$ '
                         || replace(to_char(COALESCE(p.taxa_entrega, 0), v_fmt), '.', ',') || ').')::text;
    RETURN;
  END IF;
  UPDATE carniel_pedidos
     SET taxa_entrega = p_valor,
         valor_total = COALESCE(valor_total, 0) - COALESCE(taxa_entrega, 0) + p_valor,
         taxa_combinada_em = now()
   WHERE id = p.id
   RETURNING valor_total INTO v_novo;
  v_pesar := p.valor_personalizada IS NULL AND jsonb_path_exists(p.itens_pedido, '$[*] ? (@.tipo_venda == "KG")');

  -- aviso automático ao cliente (fila lida pelo n8n)
  v_tel := regexp_replace(COALESCE(p.cli_tel, ''), '\D', '', 'g');
  IF v_tel <> '' THEN
    v_msg := '*Restaurante Carniel* 🍽️' || E'\n'
      || 'O frete do seu pedido nº ' || p_numero || ' ficou *R$ ' || replace(to_char(p_valor, v_fmt), '.', ',') || '*.'
      || CASE WHEN v_pesar
              THEN E'\n' || 'O total final será confirmado depois de pesar a marmita Personalizada.'
              ELSE E'\n' || 'Total: *R$ ' || replace(to_char(v_novo, v_fmt), '.', ',') || '*' END
      || CASE WHEN upper(COALESCE(p.forma_pagamento, '')) = 'PIX'
              THEN E'\n\n' || '💳 *Pagamento por Pix*' || E'\n'
                   || CASE WHEN v_pesar THEN 'Depois de confirmado o valor final, é só pagar na chave (celular): 49 99168-0422 e mandar o comprovante aqui.'
                           ELSE 'Chave (celular): 49 99168-0422' || E'\n' || 'Depois é só mandar o comprovante aqui.' END
              ELSE '' END;
    INSERT INTO carniel_frete_aviso (pedido_id, telefone, texto) VALUES (p.id, v_tel, v_msg);
  END IF;

  RETURN QUERY SELECT ('🛵 Frete do pedido *nº ' || p_numero || '*: R$ ' || replace(to_char(p_valor, v_fmt), '.', ',')
      || E'\nTotal agora: R$ ' || replace(to_char(v_novo, v_fmt), '.', ',') || CASE WHEN v_pesar THEN ' + Personalizada a pesar' ELSE '' END
      || CASE WHEN v_tel <> '' THEN E'\n✅ O cliente' || COALESCE(' (*' || p.cli_nome || '*)', '') || ' será avisado automaticamente.'
              ELSE E'\n⚠️ Cliente sem telefone: avise à mão.' END
      || E'\n_Para corrigir, mande o comando de novo com o valor certo._')::text;
END;
$f$;
