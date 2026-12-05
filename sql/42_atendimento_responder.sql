-- ============================================================
-- SQL_42 — Gerencial > Atendimento (etapa 2: responder pelo app)
-- Cria 1 tabela nova e 2 funções novas. Não altera tabelas nem funções existentes.
--   carniel_app_respostas                      -> registro de cada envio (quem, para quem, quando)
--   gerencial_responder_preparar_carniel(...)  -> confere admin, texto e duplicado; devolve o telefone
--   gerencial_responder_confirmar_carniel(...) -> marca o resultado e grava a mensagem como "Você"
-- Seguro para rodar de novo.
-- ============================================================

CREATE TABLE IF NOT EXISTS carniel_app_respostas (
  envio_id      text PRIMARY KEY,
  tel8          text NOT NULL,
  telefone      text NOT NULL,
  texto         text NOT NULL,
  usuario       text NOT NULL,
  status        text NOT NULL DEFAULT 'ENVIANDO',
  msg_id        text,
  erro          text,
  criado_em     timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS carniel_app_respostas_tel8_idx ON carniel_app_respostas (tel8, criado_em);

CREATE OR REPLACE FUNCTION gerencial_responder_preparar_carniel(p_token text, p_tel8 text, p_texto text, p_envio text)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
DECLARE
  v_user  text := gerencial_usuario_carniel(p_token);
  v_t8    text := right(regexp_replace(COALESCE(p_tel8,''),'\D','','g'), 8);
  v_texto text := btrim(replace(COALESCE(p_texto,''), E'\r', ''), E' \n\t');
  v_tel   text;
  v_ant   carniel_app_respostas%ROWTYPE;
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;
  IF length(v_t8) < 8 OR COALESCE(p_envio,'') !~ '^[A-Za-z0-9-]{8,64}$' THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;
  IF length(v_texto) < 1 OR length(v_texto) > 1500 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'texto_invalido');
  END IF;
  IF EXISTS (SELECT 1 FROM carniel_usuarios u
              WHERE right(regexp_replace(u.telefone_whatsapp,'\D','','g'),8) = v_t8) THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;

  -- O telefone vem da própria conversa, nunca do aparelho: só responde quem já conversou
  SELECT x.telefone INTO v_tel FROM (
    SELECT telefone, criado_em AS ts FROM carniel_conversa_log WHERE tel8 = v_t8 AND direcao = 'CLIENTE'
    UNION ALL
    SELECT telefone, COALESCE(msg_em, criado_em) FROM carniel_conversa_gerente WHERE tel8 = v_t8
  ) x
  WHERE x.telefone ~ '^55[0-9]{10,11}$'
  ORDER BY x.ts DESC LIMIT 1;
  IF v_tel IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_conversa');
  END IF;

  -- Um envio por vez para o mesmo cliente
  PERFORM pg_advisory_xact_lock(hashtext('resp-' || v_t8));

  SELECT * INTO v_ant FROM carniel_app_respostas WHERE envio_id = p_envio;
  IF FOUND THEN
    IF v_ant.tel8 <> v_t8 OR v_ant.texto <> v_texto THEN
      RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
    END IF;
    IF v_ant.status = 'ENVIADO' THEN
      RETURN jsonb_build_object('ok', true, 'enviar', false, 'ja', true);
    END IF;
    IF v_ant.status = 'ENVIANDO' AND v_ant.atualizado_em > now() - interval '60 seconds' THEN
      RETURN jsonb_build_object('ok', false, 'enviar', false, 'erro', 'enviando');
    END IF;
    UPDATE carniel_app_respostas SET status = 'ENVIANDO', erro = NULL, usuario = v_user, atualizado_em = now()
     WHERE envio_id = p_envio;
  ELSE
    -- Mesmo texto para o mesmo cliente há poucos segundos = toque duplo
    IF EXISTS (SELECT 1 FROM carniel_app_respostas
                WHERE tel8 = v_t8 AND texto = v_texto AND status IN ('ENVIANDO','ENVIADO')
                  AND criado_em > now() - interval '20 seconds') THEN
      RETURN jsonb_build_object('ok', true, 'enviar', false, 'ja', true);
    END IF;
    INSERT INTO carniel_app_respostas (envio_id, tel8, telefone, texto, usuario)
    VALUES (p_envio, v_t8, v_tel, v_texto, v_user);
  END IF;

  RETURN jsonb_build_object('ok', true, 'enviar', true, 'telefone', v_tel, 'texto', v_texto, 'envio', p_envio);
END
$fn$;

CREATE OR REPLACE FUNCTION gerencial_responder_confirmar_carniel(p_envio text, p_ok boolean, p_msg_id text, p_erro text)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
DECLARE
  v carniel_app_respostas%ROWTYPE;
  v_ok boolean := COALESCE(p_ok, false) AND COALESCE(p_msg_id,'') <> '';
BEGIN
  UPDATE carniel_app_respostas
     SET status = CASE WHEN v_ok THEN 'ENVIADO' ELSE 'ERRO' END,
         msg_id = NULLIF(p_msg_id,''),
         erro = CASE WHEN v_ok THEN NULL ELSE left(COALESCE(p_erro,''), 300) END,
         atualizado_em = now()
   WHERE envio_id = p_envio
  RETURNING * INTO v;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;
  IF NOT v_ok THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'envio_falhou');
  END IF;

  -- Grava como "Você". Se o Porteiro já gravou a mesma mensagem como robô, corrige a origem.
  INSERT INTO carniel_conversa_gerente (telefone, tel8, tipo, texto, msg_id, msg_em, origem, chat)
  VALUES (v.telefone, v.tel8, 'conversation', v.texto, p_msg_id, now(), 'GERENTE', v.telefone || '@s.whatsapp.net')
  ON CONFLICT (msg_id) DO UPDATE SET origem = 'GERENTE';

  RETURN jsonb_build_object('ok', true);
END
$fn$;

-- Conferência (opcional): deve devolver 2 linhas
-- SELECT routine_name FROM information_schema.routines WHERE routine_name LIKE 'gerencial_responder%';
