-- ============================================================
-- SQL_43 — Gerencial > Atendimento (etapa 3: linha do robô)
-- Mostra no app a conversa "mensagens para mim" do número do restaurante e deixa
-- mandar comandos por ali. Cria 1 tabela nova e 4 funções novas. Não altera nada existente.
-- (usa a tabela carniel_app_respostas do SQL_42)
-- Seguro para rodar de novo.
-- ============================================================

CREATE TABLE IF NOT EXISTS carniel_robo_msgs (
  msg_id      text PRIMARY KEY,
  de          text NOT NULL,                      -- 'VOCE' (comando) ou 'ROBO' (resposta)
  tipo        text,
  texto       text,
  msg_em      timestamptz NOT NULL DEFAULT now(),
  encaminhado boolean NOT NULL DEFAULT false,     -- comando do app já entregue ao robô
  criado_em   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS carniel_robo_msgs_em_idx ON carniel_robo_msgs (msg_em);

-- Chamada pelo Porteiro: guarda a mensagem e diz se o comando deve ser entregue ao robô (uma vez só)
CREATE OR REPLACE FUNCTION carniel_robo_porteiro(p_msg_id text, p_de text, p_tipo text, p_texto text, p_seg bigint, p_comando boolean)
RETURNS boolean
LANGUAGE plpgsql
AS $fn$
BEGIN
  IF COALESCE(p_msg_id,'') = '' THEN RETURN false; END IF;
  INSERT INTO carniel_robo_msgs (msg_id, de, tipo, texto, msg_em)
  VALUES (p_msg_id, p_de, p_tipo, p_texto, CASE WHEN COALESCE(p_seg,0) > 0 THEN to_timestamp(p_seg) ELSE now() END)
  ON CONFLICT (msg_id) DO NOTHING;
  IF NOT COALESCE(p_comando,false) THEN RETURN false; END IF;
  UPDATE carniel_robo_msgs SET encaminhado = true WHERE msg_id = p_msg_id AND NOT encaminhado;
  RETURN FOUND;
END
$fn$;

CREATE OR REPLACE FUNCTION gerencial_robo_preparar_carniel(p_token text, p_texto text, p_envio text)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
DECLARE
  v_user  text := gerencial_usuario_carniel(p_token);
  v_texto text := btrim(replace(replace(COALESCE(p_texto,''), E'\r', ''), chr(8291), ''), E' \n\t');
  v_tel   constant text := '554991680422';       -- número do restaurante (conversa "mensagens para mim")
  v_ant   carniel_app_respostas%ROWTYPE;
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;
  IF COALESCE(p_envio,'') !~ '^[A-Za-z0-9-]{8,64}$' THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;
  IF length(v_texto) < 1 OR length(v_texto) > 1500 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'texto_invalido');
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('resp-ROBO'));

  SELECT * INTO v_ant FROM carniel_app_respostas WHERE envio_id = p_envio;
  IF FOUND THEN
    IF v_ant.tel8 <> 'ROBO' OR v_ant.texto <> v_texto THEN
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
    IF EXISTS (SELECT 1 FROM carniel_app_respostas
                WHERE tel8 = 'ROBO' AND texto = v_texto AND status IN ('ENVIANDO','ENVIADO')
                  AND criado_em > now() - interval '8 seconds') THEN
      RETURN jsonb_build_object('ok', true, 'enviar', false, 'ja', true);
    END IF;
    INSERT INTO carniel_app_respostas (envio_id, tel8, telefone, texto, usuario)
    VALUES (p_envio, 'ROBO', v_tel, v_texto, v_user);
  END IF;

  -- chr(8291) é uma marca invisível: diz ao Porteiro que é um comando vindo do app
  RETURN jsonb_build_object('ok', true, 'enviar', true, 'telefone', v_tel, 'texto', chr(8291) || v_texto, 'envio', p_envio);
END
$fn$;

CREATE OR REPLACE FUNCTION gerencial_robo_confirmar_carniel(p_envio text, p_ok boolean, p_msg_id text, p_erro text)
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
   WHERE envio_id = p_envio AND tel8 = 'ROBO'
  RETURNING * INTO v;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;
  IF NOT v_ok THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'envio_falhou');
  END IF;
  INSERT INTO carniel_robo_msgs (msg_id, de, tipo, texto)
  VALUES (p_msg_id, 'VOCE', 'conversation', v.texto)
  ON CONFLICT (msg_id) DO NOTHING;
  RETURN jsonb_build_object('ok', true);
END
$fn$;

CREATE OR REPLACE FUNCTION gerencial_robo_conversa_carniel(p_token text, p_limite integer DEFAULT 80)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
DECLARE
  v_lim integer := LEAST(GREATEST(COALESCE(p_limite, 80), 1), 200);
  r jsonb;
BEGIN
  IF gerencial_usuario_carniel(p_token) IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;
  WITH ult AS (SELECT * FROM carniel_robo_msgs ORDER BY msg_em DESC, criado_em DESC LIMIT v_lim)
  SELECT jsonb_build_object('ok', true, 'msgs', COALESCE(jsonb_agg(jsonb_build_object(
           'dia',  to_char(u.msg_em AT TIME ZONE 'America/Sao_Paulo', 'DD/MM'),
           'hora', to_char(u.msg_em AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
           'dir',  u.de,
           'midia', (btrim(COALESCE(u.texto,'')) = ''),
           'texto', left(CASE WHEN btrim(COALESCE(u.texto,'')) <> '' THEN u.texto
                              ELSE carniel_resumo_msg(u.tipo, u.texto) END, 3000))
           ORDER BY u.msg_em, u.criado_em), '[]'::jsonb))
    INTO r FROM ult u;
  RETURN r;
END
$fn$;

-- Conferência (opcional): deve devolver 4 linhas
-- SELECT routine_name FROM information_schema.routines
--  WHERE routine_name IN ('carniel_robo_porteiro','gerencial_robo_preparar_carniel','gerencial_robo_confirmar_carniel','gerencial_robo_conversa_carniel');
