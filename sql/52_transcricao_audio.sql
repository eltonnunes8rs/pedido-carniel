-- ============================================================
-- SQL_52 — Atendimento: transcrição dos áudios dos clientes (só no app)
--   1) tabela carniel_transcricao
--   2) funções usadas pelo fluxo "CARNIEL — TRANSCRIÇÃO DE ÁUDIO"
--   3) lista e conversa do app mostram o texto
-- O cliente não recebe nada. Não apaga nada. Seguro para rodar de novo.
-- ============================================================
BEGIN;

CREATE TABLE IF NOT EXISTS carniel_transcricao (
  msg_id        text PRIMARY KEY,
  tel8          text,
  status        text NOT NULL DEFAULT 'PEGOU',
  texto         text,
  erro          text,
  tentativas    integer NOT NULL DEFAULT 1,
  criado_em     timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);

-- Separa até p_max áudios de clientes (últimas 24 h) ainda sem texto; falha tenta até 3 vezes
CREATE OR REPLACE FUNCTION transcricao_pegar_carniel(p_max integer DEFAULT 3)
RETURNS TABLE(msg_id text)
LANGUAGE sql
AS $fn$
  WITH alvo AS (
    SELECT l.msg_id, max(l.tel8) AS tel8, max(l.criado_em) AS quando
      FROM carniel_conversa_log l
      LEFT JOIN carniel_transcricao t ON t.msg_id = l.msg_id
     WHERE l.direcao = 'CLIENTE' AND l.tipo IN ('audioMessage','pttMessage') AND COALESCE(l.msg_id,'') <> ''
       AND l.criado_em > now() - interval '24 hours'
       AND NOT EXISTS (SELECT 1 FROM carniel_usuarios u
                        WHERE right(regexp_replace(u.telefone_whatsapp,'\D','','g'),8) = l.tel8)
       AND (t.msg_id IS NULL
            OR (t.tentativas < 3 AND t.status IN ('ERRO','PEGOU') AND t.atualizado_em < now() - interval '3 minutes'))
     GROUP BY l.msg_id
     ORDER BY quando DESC
     LIMIT LEAST(GREATEST(COALESCE(p_max,3),1),10)
  )
  INSERT INTO carniel_transcricao AS c (msg_id, tel8)
  SELECT a.msg_id, a.tel8 FROM alvo a
  ON CONFLICT (msg_id) DO UPDATE
     SET status = 'PEGOU', tentativas = c.tentativas + 1, atualizado_em = now()
   WHERE c.status IN ('ERRO','PEGOU') AND c.atualizado_em < now() - interval '3 minutes'
  RETURNING c.msg_id
$fn$;

CREATE OR REPLACE FUNCTION transcricao_gravar_carniel(p_msg_id text, p_texto text, p_erro text)
RETURNS text
LANGUAGE sql
AS $fn$
  UPDATE carniel_transcricao
     SET status = CASE WHEN btrim(COALESCE(p_texto,'')) = '' THEN 'ERRO'
                       WHEN lower(p_texto) ~ '^\W*\(?inaud' THEN 'VAZIO'
                       ELSE 'OK' END,
         texto = NULLIF(left(btrim(COALESCE(p_texto,'')), 3000), ''),
         erro = NULLIF(left(COALESCE(p_erro,''), 300), ''),
         atualizado_em = now()
   WHERE msg_id = p_msg_id
  RETURNING status
$fn$;

CREATE OR REPLACE FUNCTION public.gerencial_atendimentos_carniel(p_token text, p_horas integer DEFAULT 72, p_busca text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_horas integer := LEAST(GREATEST(COALESCE(p_horas, 72), 1), 720);
  v_busca text := NULLIF(btrim(COALESCE(p_busca, '')), '');
  v_dig   text := regexp_replace(COALESCE(p_busca, ''), '\D', '', 'g');
  r jsonb;
BEGIN
  IF gerencial_usuario_carniel(p_token) IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;

  WITH usr AS (
    SELECT right(regexp_replace(telefone_whatsapp,'\D','','g'),8) AS t8 FROM carniel_usuarios
  ),
  msgs AS (
    SELECT tel8, telefone, 'CLIENTE'::text AS dir, tipo, texto, criado_em AS ts, msg_id
      FROM carniel_conversa_log WHERE direcao = 'CLIENTE' AND COALESCE(tel8,'') <> ''
    UNION ALL
    SELECT tel8, telefone, CASE origem WHEN 'GERENTE' THEN 'EQUIPE' ELSE 'BOT' END, tipo, texto, COALESCE(msg_em, criado_em), msg_id
      FROM carniel_conversa_gerente WHERE COALESCE(tel8,'') <> ''
  ),
  rec AS (
    SELECT * FROM msgs
     WHERE ts > now() - make_interval(hours => v_horas)
       AND tel8 NOT IN (SELECT t8 FROM usr)
  ),
  base AS (
    SELECT tel8,
           (array_agg(telefone ORDER BY ts DESC))[1] AS telefone,
           max(ts) AS ult_ts,
           (array_agg(msg_id ORDER BY ts DESC))[1] AS ult_msg,
           (array_agg(dir   ORDER BY ts DESC))[1] AS ult_dir,
           (array_agg(tipo  ORDER BY ts DESC))[1] AS ult_tipo,
           (array_agg(texto ORDER BY ts DESC))[1] AS ult_texto,
           max(ts) FILTER (WHERE dir <> 'CLIENTE') AS ult_saida,
           max(ts) FILTER (WHERE dir = 'EQUIPE')   AS ult_equipe
      FROM rec GROUP BY tel8
  ),
  nm AS (
    SELECT b.tel8, c.id AS cid, c.nome
      FROM base b
      LEFT JOIN LATERAL (
        SELECT c.id, c.nome FROM carniel_clientes c
         WHERE right(regexp_replace(c.telefone_whatsapp,'\D','','g'),8) = b.tel8
         ORDER BY c.id DESC LIMIT 1) c ON TRUE
  ),
  atd AS (
    SELECT nm.tel8, a.atendimento_humano, a.humano_desde, a.falhas_seguidas
      FROM nm
      JOIN LATERAL (
        SELECT * FROM carniel_atendimentos a
         WHERE a.cliente_id = nm.cid
           AND a.data_atendimento = (now() AT TIME ZONE 'America/Sao_Paulo')::date
         ORDER BY a.id DESC LIMIT 1) a ON TRUE
  ),
  enc AS (
    SELECT tel8, max(ate) AS ate FROM carniel_conversa_encerrada GROUP BY tel8
  ),
  lista AS (
    SELECT b.tel8, b.telefone, nm.nome, b.ult_ts, b.ult_dir, b.ult_tipo, b.ult_texto, b.ult_msg,
           (SELECT count(*) FROM rec x WHERE x.tel8 = b.tel8 AND x.dir = 'CLIENTE'
               AND x.ts > GREATEST(b.ult_saida, enc.ate, 'epoch'::timestamptz)
               AND NOT (COALESCE(x.tipo,'') IN ('conversation','extendedTextMessage')
                        AND carniel_msg_classe(x.texto) = 'SILENCIO'))::int AS sem_resp,
           CASE
             -- SQL_51: encerrada no 👍 e o cliente não escreveu depois
             WHEN enc.ate IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM rec r3 WHERE r3.tel8 = b.tel8 AND r3.dir = 'CLIENTE' AND r3.ts > enc.ate)
               THEN NULL
             WHEN COALESCE(atd.atendimento_humano, false)
                  AND (b.ult_equipe IS NULL OR b.ult_equipe < COALESCE(atd.humano_desde, 'epoch'::timestamptz))
               THEN 'pediu_atendente'
             WHEN COALESCE(atd.falhas_seguidas, 0) >= 2 AND b.ult_dir <> 'EQUIPE'
               THEN 'nao_entendeu'
             WHEN b.ult_dir = 'CLIENTE'
                  AND EXISTS (SELECT 1 FROM rec r2
                               WHERE r2.tel8 = b.tel8 AND r2.dir = 'CLIENTE'
                                 AND r2.ts > GREATEST(b.ult_saida, enc.ate, '-infinity'::timestamptz)
                                 AND r2.ts > now() - interval '24 hours'
                                 AND COALESCE(r2.tipo,'') <> 'stickerMessage'
                                 AND NOT (COALESCE(r2.tipo,'') IN ('conversation','extendedTextMessage')
                                          AND carniel_msg_classe(r2.texto) = 'SILENCIO'))
               THEN 'aguardando'
             ELSE NULL
           END AS motivo
      FROM base b
      JOIN nm USING (tel8)
      LEFT JOIN atd USING (tel8)
      LEFT JOIN enc USING (tel8)
     WHERE COALESCE(nm.nome,'') <> 'Restaurante Carniel'
       AND (v_busca IS NULL
            OR COALESCE(nm.nome,'') ILIKE '%' || v_busca || '%'
            OR (length(v_dig) >= 3 AND b.telefone LIKE '%' || v_dig || '%'))
  )
  SELECT jsonb_build_object(
           'ok', true,
           'pode_encerrar', true,
           'precisam', (SELECT count(*) FROM lista WHERE motivo IS NOT NULL),
           'conversas', COALESCE((SELECT jsonb_agg(x ORDER BY (x->>'precisa') DESC, (x->>'ts')::bigint DESC) FROM (
              SELECT jsonb_build_object(
                       'tel8', l.tel8,
                       'tel', l.telefone,
                       'nome', NULLIF(btrim(COALESCE(l.nome,'')), ''),
                       'ts', extract(epoch FROM l.ult_ts)::bigint,
                       'quando', CASE WHEN (l.ult_ts AT TIME ZONE 'America/Sao_Paulo')::date = (now() AT TIME ZONE 'America/Sao_Paulo')::date
                                      THEN to_char(l.ult_ts AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI')
                                      ELSE to_char(l.ult_ts AT TIME ZONE 'America/Sao_Paulo', 'DD/MM HH24:MI') END,
                       'dir', l.ult_dir,
                       'midia', carniel_msg_midia(l.ult_tipo),
                       'resumo', left(regexp_replace(COALESCE(
                           (SELECT '🎤 ' || t.texto FROM carniel_transcricao t
                             WHERE l.ult_dir = 'CLIENTE' AND t.msg_id = l.ult_msg AND t.status = 'OK'),
                           carniel_resumo_msg(l.ult_tipo, l.ult_texto)), '\s+', ' ', 'g'), 90),
                       'precisa', (l.motivo IS NOT NULL)::text,
                       'motivo', l.motivo,
                       'sem_resp', l.sem_resp) AS x
                FROM lista l
               ORDER BY (l.motivo IS NOT NULL) DESC, l.ult_ts DESC
               LIMIT 80) t), '[]'::jsonb)
         ) INTO r;
  RETURN r;
END
$function$;

CREATE OR REPLACE FUNCTION public.gerencial_conversa_carniel(p_token text, p_tel8 text, p_limite integer DEFAULT 120)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_t8  text := right(regexp_replace(COALESCE(p_tel8,''),'\D','','g'), 8);
  v_lim integer := LEAST(GREATEST(COALESCE(p_limite, 120), 1), 300);
  r jsonb;
BEGIN
  IF gerencial_usuario_carniel(p_token) IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;
  IF length(v_t8) < 8 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;
  IF EXISTS (SELECT 1 FROM carniel_usuarios u
              WHERE right(regexp_replace(u.telefone_whatsapp,'\D','','g'),8) = v_t8) THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;

  WITH msgs AS (
    SELECT telefone, 'CLIENTE'::text AS dir, tipo, texto, criado_em AS ts, msg_id
      FROM carniel_conversa_log WHERE direcao = 'CLIENTE' AND tel8 = v_t8
    UNION ALL
    SELECT telefone, CASE origem WHEN 'GERENTE' THEN 'EQUIPE' ELSE 'BOT' END, tipo, texto, COALESCE(msg_em, criado_em), msg_id
      FROM carniel_conversa_gerente WHERE tel8 = v_t8
  ),
  ult AS (SELECT * FROM msgs ORDER BY ts DESC LIMIT v_lim),
  cli AS (
    SELECT c.id, c.nome, c.convenio, c.bloqueado FROM carniel_clientes c
     WHERE right(regexp_replace(c.telefone_whatsapp,'\D','','g'),8) = v_t8
     ORDER BY c.id DESC LIMIT 1
  )
  SELECT jsonb_build_object(
    'ok', true,
    'tel8', v_t8,
    'tel', (SELECT telefone FROM ult ORDER BY ts DESC LIMIT 1),
    'cliente_id', (SELECT id FROM cli), 'nome', (SELECT NULLIF(btrim(nome),'') FROM cli),
    'convenio', COALESCE((SELECT convenio FROM cli), false),
    'bloqueado', COALESCE((SELECT bloqueado FROM cli), false),
    'humano', COALESCE((SELECT a.atendimento_humano FROM cli JOIN carniel_atendimentos a ON a.cliente_id = cli.id
                         WHERE a.data_atendimento = (now() AT TIME ZONE 'America/Sao_Paulo')::date
                         ORDER BY a.id DESC LIMIT 1), false),
    'encerrado_ate', COALESCE((SELECT extract(epoch FROM max(ate))::bigint FROM carniel_conversa_encerrada WHERE tel8 = v_t8), 0),
    'msgs', COALESCE((SELECT jsonb_agg(jsonb_build_object(
              'ts', extract(epoch FROM u.ts)::bigint,
              'dia', to_char(u.ts AT TIME ZONE 'America/Sao_Paulo', 'DD/MM'),
              'hora', to_char(u.ts AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI'),
              'dir', u.dir,
              'midia', carniel_msg_midia(u.tipo),
              'texto', left(carniel_resumo_msg(u.tipo, u.texto) || COALESCE(
                (SELECT E'\n📝 *Transcrição automática:*\n' || t.texto FROM carniel_transcricao t
                  WHERE u.dir = 'CLIENTE' AND t.msg_id = u.msg_id AND t.status = 'OK'), ''), 1500)) ORDER BY u.ts) FROM ult u), '[]'::jsonb)
  ) INTO r;
  RETURN r;
END
$function$;

COMMIT;

SELECT count(*) AS audios_das_ultimas_24h
  FROM carniel_conversa_log
 WHERE direcao = 'CLIENTE' AND tipo IN ('audioMessage','pttMessage') AND criado_em > now() - interval '24 hours';
