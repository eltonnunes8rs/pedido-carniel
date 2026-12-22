-- SQL 66 (21/12/2026): card "Notas" no Gerencial — anotações para o caixa com Resolvido / Reabrir e contador.
--  As anotações que já existem (3 de hoje) entram como RESOLVIDAS, para o contador começar zerado.
--  A impressão não muda. Pode rodar mais de uma vez. Node "Execute a SQL query2", campo Query. Depois responder "rodei".

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'carniel_anotacoes' AND column_name = 'resolvida_em') THEN
    ALTER TABLE carniel_anotacoes ADD COLUMN resolvida_em timestamptz, ADD COLUMN resolvida_por text;
    UPDATE carniel_anotacoes SET resolvida_em = now(), resolvida_por = 'automático (SQL 66)';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION gerencial_anotacao_carniel(
  p_token text, p_acao text, p_cliente_id integer DEFAULT NULL, p_texto text DEFAULT NULL, p_id integer DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $f$
-- SQL 66 (21/12/2026): + resolver, reabrir, contar; listar devolve pendentes e resolvidas dos últimos 7 dias (base: SQL 65)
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

  IF p_acao = 'contar' THEN
    RETURN jsonb_build_object('ok', true, 'n', (SELECT count(*) FROM carniel_anotacoes a
                                                 WHERE a.resolvida_em IS NULL AND a.status_impressao <> 'CANCELADO'));
  END IF;

  IF p_acao = 'listar' THEN
    RETURN jsonb_build_object('ok', true,
      'n', (SELECT count(*) FROM carniel_anotacoes a WHERE a.resolvida_em IS NULL AND a.status_impressao <> 'CANCELADO'),
      'lista', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
                 'id', a.id,
                 'cliente', COALESCE(NULLIF(btrim(c.nome), ''), '(sem nome)'),
                 'tel', c.telefone_whatsapp,
                 'dia', to_char(a.criado_em AT TIME ZONE 'America/Sao_Paulo', 'DD/MM'),
                 'hora', to_char(a.criado_em AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
                 'texto', a.texto,
                 'por', a.criado_por,
                 'status', a.status_impressao,
                 'tentativas', a.tentativas,
                 'erro', a.erro_impressao,
                 'resolvida', a.resolvida_em IS NOT NULL,
                 'resolvida_dia', to_char(a.resolvida_em AT TIME ZONE 'America/Sao_Paulo', 'DD/MM'),
                 'resolvida_hora', to_char(a.resolvida_em AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
                 'resolvida_por', a.resolvida_por)
               ORDER BY (a.resolvida_em IS NOT NULL), COALESCE(a.resolvida_em, a.criado_em) DESC, a.id DESC)
          FROM carniel_anotacoes a LEFT JOIN carniel_clientes c ON c.id = a.cliente_id
         WHERE a.status_impressao <> 'CANCELADO'
           AND (a.resolvida_em IS NULL OR a.resolvida_em > now() - interval '7 days')), '[]'::jsonb));
  END IF;

  IF p_acao = 'resolver' THEN
    UPDATE carniel_anotacoes a SET resolvida_em = now(), resolvida_por = v_nome
     WHERE a.id = p_id AND a.resolvida_em IS NULL;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'erro', 'ja_resolvida'); END IF;
    RETURN jsonb_build_object('ok', true);
  END IF;

  IF p_acao = 'reabrir' THEN
    UPDATE carniel_anotacoes a SET resolvida_em = NULL, resolvida_por = NULL
     WHERE a.id = p_id AND a.resolvida_em IS NOT NULL;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'erro', 'ja_aberta'); END IF;
    RETURN jsonb_build_object('ok', true);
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

SELECT 'PASSO_66_OK' AS resultado,
  (SELECT count(*) FROM carniel_anotacoes WHERE resolvida_em IS NULL) AS pendentes,
  (SELECT count(*) FROM carniel_anotacoes WHERE resolvida_em IS NOT NULL) AS resolvidas;
