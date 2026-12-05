-- 45: Gerencial > Cozinha (fase 1). Marca pedido PRONTO e avisa o cliente (chave liga/desliga, começa DESLIGADA).
-- Cria 1 tabela nova, 1 configuração e 4 funções novas. Não altera pedidos nem impressão. Pode rodar mais de uma vez.
BEGIN;

CREATE TABLE IF NOT EXISTS carniel_pedido_etapas (
  pedido_id        integer PRIMARY KEY REFERENCES carniel_pedidos(id) ON DELETE CASCADE,
  pronta_em        timestamptz,
  pronta_por       text,
  aviso_status     text,          -- PENDENTE | ENVIANDO | ENVIADO | DESLIGADO | SEM_FONE | CANCELADO | EXPIRADO | ERRO
  aviso_apos       timestamptz,
  aviso_enviado_em timestamptz,
  aviso_erro       text
);

INSERT INTO carniel_config (chave, valor, descricao)
SELECT 'aviso_pronta_ativo', '0', 'Avisar o cliente no WhatsApp quando a cozinha marcar PRONTA (1 liga, 0 desliga)'
 WHERE NOT EXISTS (SELECT 1 FROM carniel_config WHERE chave = 'aviso_pronta_ativo');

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
  ), j AS (
    SELECT ped.*,
           (pronta_em IS NOT NULL AND NOT COALESCE(alterado, false)) AS pronta,
           jsonb_build_object(
             'id', id, 'n', n, 'cliente', cliente,
             'tipo', CASE WHEN upper(tipo_entrega) IN ('ENTREGA', 'RETIRADA') THEN upper(tipo_entrega) END,
             'hora', to_char(data_finalizacao AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
             'pronta_hora', to_char(pronta_em AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
             'alterado', COALESCE(alterado, false),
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
           'preparar', COALESCE(jsonb_agg(o ORDER BY data_finalizacao, id) FILTER (WHERE NOT pronta AND status_impressao = 'IMPRESSO'), '[]'::jsonb),
           'prontas', COALESCE(jsonb_agg(o ORDER BY pronta_em DESC, id DESC) FILTER (WHERE pronta), '[]'::jsonb))
    INTO r FROM j;
  RETURN r;
END
$fn$;

CREATE OR REPLACE FUNCTION gerencial_cozinha_acao_carniel(p_token text, p_acao text, p_pedido_id integer DEFAULT NULL, p_ativo boolean DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $fn$
DECLARE
  v_nome text := gerencial_usuario_carniel(p_token);
  v_hoje date := (now() AT TIME ZONE 'America/Sao_Paulo')::date;
  v_ligado boolean;
  v_fone text;
  v_cli text;
  v_ant text;
  v_st text;
BEGIN
  IF v_nome IS NULL THEN RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao'); END IF;

  IF p_acao = 'chave' THEN
    UPDATE carniel_config SET valor = CASE WHEN p_ativo THEN '1' ELSE '0' END, data_atualizacao = now()
     WHERE chave = 'aviso_pronta_ativo';
    IF NOT COALESCE(p_ativo, false) THEN
      UPDATE carniel_pedido_etapas SET aviso_status = 'CANCELADO' WHERE aviso_status = 'PENDENTE';
    END IF;
    RETURN jsonb_build_object('ok', true, 'aviso_ativo', COALESCE(p_ativo, false));
  END IF;

  SELECT regexp_replace(COALESCE(c.telefone_whatsapp, ''), '\D', '', 'g'), COALESCE(c.nome, '')
    INTO v_fone, v_cli
    FROM carniel_pedidos p LEFT JOIN carniel_clientes c ON c.id = p.cliente_id
   WHERE p.id = p_pedido_id AND p.status = 'FINALIZADO'
     AND (p.data_finalizacao AT TIME ZONE 'America/Sao_Paulo')::date = v_hoje
     FOR UPDATE OF p;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'erro', 'pedido_mudou'); END IF;

  SELECT aviso_status INTO v_ant FROM carniel_pedido_etapas WHERE pedido_id = p_pedido_id FOR UPDATE;

  IF p_acao = 'desfazer' THEN
    UPDATE carniel_pedido_etapas
       SET pronta_em = NULL, aviso_status = CASE WHEN aviso_status = 'PENDENTE' THEN 'CANCELADO' ELSE aviso_status END
     WHERE pedido_id = p_pedido_id;
    RETURN jsonb_build_object('ok', true, 'ja_avisado', COALESCE(v_ant IN ('ENVIANDO', 'ENVIADO'), false));
  END IF;

  IF p_acao IS DISTINCT FROM 'pronta' THEN RETURN jsonb_build_object('ok', false, 'erro', 'chave_invalida'); END IF;

  v_ligado := EXISTS (SELECT 1 FROM carniel_config WHERE chave = 'aviso_pronta_ativo' AND valor = '1');
  v_st := CASE
            WHEN v_ant IN ('ENVIANDO', 'ENVIADO') THEN v_ant               -- nunca avisa duas vezes
            WHEN NOT v_ligado THEN 'DESLIGADO'
            WHEN length(v_fone) NOT BETWEEN 10 AND 13 OR right(v_fone, 8) = '91680422' OR v_cli ILIKE 'Restaurante Carniel%' THEN 'SEM_FONE'
            ELSE 'PENDENTE'
          END;

  INSERT INTO carniel_pedido_etapas AS e (pedido_id, pronta_em, pronta_por, aviso_status, aviso_apos)
  VALUES (p_pedido_id, now(), v_nome, v_st, now() + interval '60 seconds')
  ON CONFLICT (pedido_id) DO UPDATE
     SET pronta_em = now(), pronta_por = v_nome, aviso_status = v_st,
         aviso_apos = CASE WHEN v_st = 'PENDENTE' THEN now() + interval '60 seconds' ELSE e.aviso_apos END,
         aviso_erro = NULL;

  RETURN jsonb_build_object('ok', true, 'agendar', v_st = 'PENDENTE', 'aviso', v_st);
END
$fn$;

-- Chamada pelo n8n depois da espera: entrega os avisos vencidos (uma vez só)
CREATE OR REPLACE FUNCTION cozinha_aviso_pegar_carniel()
RETURNS TABLE(r_pedido_id integer, r_telefone text, r_texto text) LANGUAGE plpgsql AS $fn$
#variable_conflict use_column
BEGIN
  UPDATE carniel_pedido_etapas SET aviso_status = 'EXPIRADO'
   WHERE aviso_status = 'PENDENTE' AND aviso_apos < now() - interval '30 minutes';
  IF NOT EXISTS (SELECT 1 FROM carniel_config WHERE chave = 'aviso_pronta_ativo' AND valor = '1') THEN RETURN; END IF;

  RETURN QUERY
  WITH peg AS (
    UPDATE carniel_pedido_etapas e SET aviso_status = 'ENVIANDO'
      FROM carniel_pedidos p
     WHERE p.id = e.pedido_id AND p.status = 'FINALIZADO'
       AND e.aviso_status = 'PENDENTE' AND e.pronta_em IS NOT NULL AND e.aviso_apos <= now()
    RETURNING e.pedido_id, p.cliente_id, p.numero_preparo, upper(COALESCE(p.tipo_entrega, '')) AS tipo
  )
  SELECT peg.pedido_id,
         regexp_replace(c.telefone_whatsapp, '\D', '', 'g')::text,
         ('*Restaurante Carniel* 🍽️' || E'\n' || 'Seu pedido' || COALESCE(' nº ' || peg.numero_preparo, '') || ' está pronto ✅'
           || CASE peg.tipo WHEN 'ENTREGA' THEN E'\n' || 'Agora é só aguardar a entrega.'
                            WHEN 'RETIRADA' THEN E'\n' || 'Pode vir buscar 😊' ELSE '' END)::text
    FROM peg JOIN carniel_clientes c ON c.id = peg.cliente_id;
END
$fn$;

CREATE OR REPLACE FUNCTION cozinha_aviso_confirmar_carniel(p_pedido_id integer, p_ok boolean, p_erro text DEFAULT NULL)
RETURNS void LANGUAGE sql AS $fn$
  UPDATE carniel_pedido_etapas
     SET aviso_status = CASE WHEN p_ok THEN 'ENVIADO' ELSE 'ERRO' END,
         aviso_enviado_em = CASE WHEN p_ok THEN now() END,
         aviso_erro = NULLIF(left(COALESCE(p_erro, ''), 300), '')
   WHERE pedido_id = p_pedido_id AND aviso_status = 'ENVIANDO';
$fn$;

COMMIT;
SELECT 'OK' AS resultado, valor AS aviso_ligado FROM carniel_config WHERE chave = 'aviso_pronta_ativo';
