-- SQL 65 (21/12/2026): anotação para o caixa
--  O gerente escolhe o cliente no app, escreve um texto livre e a folha sai SÓ na impressora do gerente.
--  Não é pedido: não tem número, não vai para a cozinha, não entra em Entregas, relatório nem totais.
--  Fica numa tabela própria (carniel_anotacoes) com quem anotou. A impressora do gerente recebe como "folha"
--  (mesmo caminho da lista dos fixos), então a impressora e o node MONTA COMANDA não mudam.
-- Pode rodar mais de uma vez. Depois das 14:00. Node "Execute a SQL query2", campo Query. Depois responder "rodei".

CREATE TABLE IF NOT EXISTS carniel_anotacoes (
  id serial PRIMARY KEY,
  cliente_id integer NOT NULL,
  texto text NOT NULL,
  criado_por text NOT NULL,
  criado_em timestamptz NOT NULL DEFAULT now(),
  status_impressao text NOT NULL DEFAULT 'PENDENTE',
  tentativas integer NOT NULL DEFAULT 0,
  data_impressao timestamptz,
  erro_impressao text
);
CREATE INDEX IF NOT EXISTS carniel_anotacoes_criado_em ON carniel_anotacoes (criado_em);

-- tela do app (só admin): criar, listar as de hoje, imprimir de novo, cancelar
CREATE OR REPLACE FUNCTION gerencial_anotacao_carniel(
  p_token text, p_acao text, p_cliente_id integer DEFAULT NULL, p_texto text DEFAULT NULL, p_id integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $f$
-- SQL 65 (21/12/2026)
DECLARE
  v_nome text := gerencial_usuario_carniel(p_token);
  v_txt  text;
  v_id   integer;
BEGIN
  IF v_nome IS NULL THEN RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao'); END IF;

  IF p_acao = 'criar' THEN
    IF NOT EXISTS (SELECT 1 FROM carniel_clientes c WHERE c.id = p_cliente_id) THEN
      RETURN jsonb_build_object('ok', false, 'erro', 'cliente_nao_existe');
    END IF;
    v_txt := btrim(replace(COALESCE(p_texto, ''), E'\r', ''));
    IF v_txt = '' THEN RETURN jsonb_build_object('ok', false, 'erro', 'texto_vazio'); END IF;
    IF length(v_txt) > 600 THEN RETURN jsonb_build_object('ok', false, 'erro', 'texto_longo'); END IF;
    INSERT INTO carniel_anotacoes (cliente_id, texto, criado_por) VALUES (p_cliente_id, v_txt, v_nome) RETURNING id INTO v_id;
    RETURN jsonb_build_object('ok', true, 'id', v_id);
  END IF;

  IF p_acao = 'listar' THEN
    RETURN jsonb_build_object('ok', true, 'lista', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', a.id,
               'cliente', COALESCE(NULLIF(btrim(c.nome), ''), '(sem nome)'),
               'hora', to_char(a.criado_em AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
               'texto', a.texto,
               'status', a.status_impressao,
               'tentativas', a.tentativas,
               'erro', a.erro_impressao) ORDER BY a.criado_em DESC, a.id DESC)
        FROM carniel_anotacoes a LEFT JOIN carniel_clientes c ON c.id = a.cliente_id
       WHERE (a.criado_em AT TIME ZONE 'America/Sao_Paulo')::date = (now() AT TIME ZONE 'America/Sao_Paulo')::date), '[]'::jsonb));
  END IF;

  IF p_acao = 'reimprimir' THEN
    UPDATE carniel_anotacoes a SET status_impressao = 'PENDENTE', tentativas = 0, erro_impressao = NULL
     WHERE a.id = p_id AND a.criado_em > now() - interval '12 hours' AND a.status_impressao <> 'IMPRIMINDO';
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'erro', 'antiga'); END IF;
    RETURN jsonb_build_object('ok', true);
  END IF;

  IF p_acao = 'cancelar' THEN
    UPDATE carniel_anotacoes a SET status_impressao = 'CANCELADO'
     WHERE a.id = p_id AND a.status_impressao IN ('PENDENTE', 'ERRO');
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'erro', 'ja_imprimiu'); END IF;
    RETURN jsonb_build_object('ok', true);
  END IF;

  RETURN jsonb_build_object('ok', false, 'erro', 'chave_invalida');
END
$f$;

-- fila da impressora do gerente: primeiro as anotações; se não houver, o que já existia (gerente_reserva_carniel)
CREATE OR REPLACE FUNCTION gerente_reserva_nota_carniel(p_reservar boolean)
RETURNS TABLE(pedido_id integer, status text, numero_preparo integer, itens_pedido jsonb, endereco_entrega text,
              tipo_entrega text, forma_pagamento text, taxa_entrega numeric, troco_para numeric, lat_long text,
              observacao text, valor_total numeric, data_hora text, cliente_nome text, cliente_telefone text, pendentes integer)
LANGUAGE plpgsql AS $f$
-- SQL 65 (21/12/2026): anotação para o caixa sai como folha (status LISTA) com id negativo
DECLARE
  v_pend integer;
  v_id   integer;
  a      record;
  v_d    text;
  v_num  text;
  v_tel  text;
  v_lin  jsonb;
BEGIN
  SELECT COUNT(*)::integer INTO v_pend
    FROM carniel_anotacoes n
   WHERE n.criado_em > now() - interval '12 hours' AND n.tentativas < 5
     AND (n.status_impressao IN ('PENDENTE', 'ERRO')
          OR (n.status_impressao = 'IMPRIMINDO' AND n.data_impressao < now() - interval '2 minutes'));

  IF COALESCE(p_reservar, false) AND v_pend > 0 THEN
    SELECT n.id INTO v_id
      FROM carniel_anotacoes n
     WHERE n.criado_em > now() - interval '12 hours' AND n.tentativas < 5
       AND (n.status_impressao IN ('PENDENTE', 'ERRO')
            OR (n.status_impressao = 'IMPRIMINDO' AND n.data_impressao < now() - interval '2 minutes'))
     ORDER BY n.criado_em, n.id LIMIT 1 FOR UPDATE SKIP LOCKED;

    IF v_id IS NOT NULL THEN
      UPDATE carniel_anotacoes n SET status_impressao = 'IMPRIMINDO', tentativas = n.tentativas + 1, data_impressao = now()
       WHERE n.id = v_id;
      SELECT n.texto, n.criado_em, COALESCE(NULLIF(btrim(c.nome), ''), 'Cliente') AS nome, c.telefone_whatsapp AS tel
        INTO a FROM carniel_anotacoes n LEFT JOIN carniel_clientes c ON c.id = n.cliente_id WHERE n.id = v_id;

      v_d := regexp_replace(COALESCE(a.tel, ''), '\D', '', 'g');
      IF v_d LIKE '55%' AND length(v_d) >= 12 THEN v_d := substr(v_d, 3); END IF;
      IF length(v_d) >= 10 THEN
        v_num := substr(v_d, 3);
        IF length(v_num) = 8 THEN v_num := '9' || v_num; END IF;
        v_tel := '(' || left(v_d, 2) || ') ' || left(v_num, length(v_num) - 4) || '-' || right(v_num, 4);
      END IF;

      v_lin := jsonb_build_array(
                 jsonb_build_object('texto', 'ANOTAÇÃO PARA O CAIXA', 'estilo', 'destaque'),
                 jsonb_build_object('texto', to_char(a.criado_em AT TIME ZONE 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'), 'estilo', 'normal'),
                 jsonb_build_object('texto', 'Cliente: ' || a.nome, 'estilo', 'negrito'))
               || CASE WHEN v_tel IS NOT NULL THEN jsonb_build_array(jsonb_build_object('texto', 'Tel: ' || v_tel, 'estilo', 'normal')) ELSE '[]'::jsonb END
               || jsonb_build_array(jsonb_build_object('texto', '', 'estilo', 'separador'))
               || COALESCE((SELECT jsonb_agg(jsonb_build_object('texto', t.l, 'estilo', 'negrito') ORDER BY t.o)
                              FROM regexp_split_to_table(a.texto, E'\n') WITH ORDINALITY AS t(l, o)), '[]'::jsonb);

      RETURN QUERY SELECT -v_id, 'LISTA'::text, NULL::integer, jsonb_build_object('linhas', v_lin), NULL::text,
                          NULL::text, NULL::text, NULL::numeric, NULL::numeric, NULL::text,
                          NULL::text, NULL::numeric, NULL::text, NULL::text, NULL::text, v_pend;
      RETURN;
    END IF;
  END IF;

  RETURN QUERY SELECT g.pedido_id, g.status, g.numero_preparo, g.itens_pedido, g.endereco_entrega,
                      g.tipo_entrega, g.forma_pagamento, g.taxa_entrega, g.troco_para, g.lat_long,
                      g.observacao, g.valor_total, g.data_hora, g.cliente_nome, g.cliente_telefone,
                      (g.pendentes + v_pend)::integer
                 FROM gerente_reserva_carniel(p_reservar) g;
END
$f$;

-- confirmação da impressão: id negativo = anotação
DO $$
DECLARE
  d text;
  anc text := E'BEGIN\n    IF lower(COALESCE(p_destino, '''')) IN (''etiqueta'', ''gerente'') THEN';
  novo text;
BEGIN
  d := pg_get_functiondef('impressao_confirma_carniel(integer,boolean,text,text)'::regprocedure);
  IF position('SQL 65' in d) > 0 THEN
    RAISE NOTICE 'impressao_confirma_carniel: SQL 65 ja aplicado';
    RETURN;
  END IF;
  IF (length(d) - length(replace(d, anc, ''))) / length(anc) <> 1 THEN
    RAISE EXCEPTION 'impressao_confirma_carniel: ancora nao encontrada 1 vez';
  END IF;
  novo := E'BEGIN\n    -- SQL 65 (21/12/2026): id negativo = anotação para o caixa\n    IF p_id < 0 THEN\n'
       || E'        RETURN QUERY\n        UPDATE carniel_anotacoes a\n'
       || E'        SET status_impressao = CASE WHEN p_sucesso THEN ''IMPRESSO'' ELSE ''ERRO'' END,\n'
       || E'            data_impressao   = NOW(),\n'
       || E'            erro_impressao   = CASE WHEN p_sucesso THEN NULL ELSE NULLIF(p_erro, '''') END\n'
       || E'        WHERE a.id = -p_id AND a.status_impressao = ''IMPRIMINDO''\n'
       || E'        RETURNING p_id, a.status_impressao::text, a.tentativas, a.erro_impressao;\n'
       || E'        RETURN;\n    END IF;\n'
       || E'    IF lower(COALESCE(p_destino, '''')) IN (''etiqueta'', ''gerente'') THEN';
  EXECUTE replace(d, anc, novo);
END $$;

SELECT 'PASSO_65_OK' AS resultado,
  (SELECT count(*) FROM carniel_anotacoes) AS anotacoes,
  position('SQL 65' in pg_get_functiondef('impressao_confirma_carniel(integer,boolean,text,text)'::regprocedure)) > 0 AS confirma_ok,
  (SELECT count(*) FROM pg_proc WHERE proname IN ('gerencial_anotacao_carniel', 'gerente_reserva_nota_carniel')) AS funcoes;
