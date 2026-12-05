-- ============================================================
-- SQL_51 — Atendimento: "obrigado" não volta para sem resposta + botão 👍 Encerrar
--   1) carniel_msg_classe: reconhece mais frases de encerramento
--   2) tabela carniel_conversa_encerrada (quem encerrou, quando, joinha)
--   3) lista/conversa do app e alerta do grupo respeitam o encerrado
--   4) funções do botão 👍
-- Não apaga nada. Seguro para rodar de novo.
-- ============================================================
BEGIN;

CREATE TABLE IF NOT EXISTS carniel_conversa_encerrada (
  id        bigserial PRIMARY KEY,
  tel8      text NOT NULL,
  telefone  text,
  ate       timestamptz NOT NULL,
  msg_id    text,
  usuario   text NOT NULL,
  joinha    text NOT NULL DEFAULT 'NAO',
  erro      text,
  criado_em timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS carniel_conversa_encerrada_tel8_idx ON carniel_conversa_encerrada (tel8, ate);

CREATE OR REPLACE FUNCTION public.carniel_msg_classe(p_texto text)
RETURNS text LANGUAGE plpgsql IMMUTABLE AS $f$
DECLARE
    t text := btrim(translate(lower(COALESCE(p_texto, '')),
              'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ',
              'aaaaaeeeeiiiiooooouuuucaaaaaeeeeiiiiooooouuuuc'));
    w text;
    v_saud boolean;
    v_agr  boolean;
    v_resto text;
BEGIN
    IF t = '' THEN RETURN 'SILENCIO'; END IF;

    -- link sozinho ou golpe com link
    IF t ~ '(https?://|www\.)' THEN
        IF t ~ '(recebi|ganhei|premio|resgat).*r\$' THEN RETURN 'SILENCIO'; END IF;
        t := btrim(regexp_replace(t, '(https?://|www\.)\S+', ' ', 'g'));
        IF t !~ '[a-z0-9]' THEN RETURN 'SILENCIO'; END IF;
    END IF;

    -- sem letra nem número: só "?" é urgente; emoji/pontuação não avisa
    IF t !~ '[a-z0-9]' THEN
        RETURN CASE WHEN position('?' IN t) > 0 THEN 'URGENTE' ELSE 'SILENCIO' END;
    END IF;

    -- número solto
    IF t ~ '^[0-9]{1,2}[ !.]*$' THEN RETURN 'SILENCIO'; END IF;

    -- só palavras, com letras repetidas reduzidas (Booom diaaa -> bom dia)
    w := btrim(regexp_replace(t, '[^a-z0-9]+', ' ', 'g'));
    w := regexp_replace(w, '([a-z])\1+', '\1', 'g');
    w := btrim(regexp_replace(w, '\mate (amanha|mais|logo|depois)\M', ' ', 'g'));

    IF w ~ '\m(cancel[a-z]*|saiu|vindo|chego|chegou|cheguei|chegando|chegar|demor[a-z]*|cade|ainda nao|(esta|estara|ta|sera que esta) pront[a-z]*|conseg[a-z]* (trazer|entregar|levar|mandar)|esqueci[a-z]*|erei|amanha|esperando|atrasad[a-z]*|que horas)\M' THEN
        RETURN 'URGENTE';
    END IF;

    v_saud := w ~ '\m(oi|oie|ola|opa|eai|bom dia|boa tarde|boa noite|(tudo|td) (bem|bm|certo|bom))\M';
    v_agr  := w ~ '\m(obrigad[a-z]*|brigad[a-z]*|pbrigad[oa]|obg[a-z]*|obri|valeu|vlw|agradec[a-z]*)\M';

    -- tira expressões e palavras que não pedem nada; se não sobrar nada, é só cortesia
    -- SQL_51: despedidas e respostas a um agradecimento ("eu que agradeço", "por avisar", "ótimo final de semana")
    IF w ~ '\m(tenha|tenho|tenham) (um|uma)\M' THEN v_agr := true; END IF;
    w := btrim(regexp_replace(w, '\m((tenha|tenho|tenham) )?((um|uma) )?(bom|boa|otimo|otima|lindo|linda|abencoado|abencoada|excelente) (almoco|trabalho|final de semana|fim de semana|semana|descanso)\M', ' ', 'g'));
    w := regexp_replace(w, '\m(tenha|tenho|tenham) (um|uma) (bom|boa|otimo|otima|lindo|linda|abencoado|abencoada|excelente) (dia|tarde|noite)\M', ' ', 'g');
    IF v_agr THEN
        w := regexp_replace(w, '\m((por|pelo|pela) (avisar|aviso|atendimento|atencao|carinho|informacao|informar)|(eu )?(e )?((q|que|quem) )?agradec[a-z]*|pbrigad[oa]|brigadao|obrigadao|eu|gracas a deus|amiga|amigo|querida|querido)\M', ' ', 'g');
    END IF;
    w := btrim(w);
    v_resto := regexp_replace(w, '\m(bom dia|boa tarde|boa noite|(tudo|td) (bem|bm|certo|bom)|ta bom|de nada|bom (almoco|trabalho|final de semana|fim de semana)|deus abencoe)\M', ' ', 'g');
    v_resto := regexp_replace(v_resto, '\m(oi|oie|ola|opa|eai|obrigad[a-z]*|brigad[oa]s?|brigadao|obg[a-z]*|obri|valeu|vlw|ok|okay|okey|blz|beleza|certo|show|top|combinado|tmj|ta|joia|perfeito|imagina|igualmente|otimo|otima|legal|amem|entao|ah|aham|uhum|isso|mesmo|muito|vc|vcs|voce|voces|tb|tambem|pra|k|(ha|he|hi)+h?|(rs)+)\M', ' ', 'g');
    IF v_agr OR w ~ '\m(ok|okay|blz|beleza|certo|combinado|show)\M' THEN
        v_resto := regexp_replace(v_resto, '\msim\M', ' ', 'g');
    END IF;

    IF btrim(v_resto) = '' THEN
        RETURN CASE WHEN v_saud AND NOT v_agr THEN 'SAUDACAO' ELSE 'SILENCIO' END;
    END IF;

    RETURN 'NORMAL';
END;
$f$;

CREATE OR REPLACE FUNCTION public.alerta_sem_resposta_carniel()
 RETURNS TABLE(destino text, texto text)
 LANGUAGE plpgsql
AS $function$
#variable_conflict use_column
DECLARE
    v_grupo text;
    v_abre  time;
    v_fecha time;
    v_agora time := (now() AT TIME ZONE 'America/Sao_Paulo')::time;
BEGIN
    SELECT COALESCE(MAX(valor) FILTER (WHERE chave = 'whatsapp_equipe'), ''),
           COALESCE(MAX(valor) FILTER (WHERE chave = 'horario_abre'),  '09:30')::time,
           COALESCE(MAX(valor) FILTER (WHERE chave = 'horario_fecha'), '13:30')::time
      INTO v_grupo, v_abre, v_fecha
      FROM carniel_config;

    IF v_grupo = '' OR v_agora < v_abre OR v_agora > v_fecha + interval '30 minutes' THEN
        RETURN;
    END IF;

    RETURN QUERY
    WITH ult AS (
        SELECT DISTINCT ON (l.tel8) l.id, l.tel8, l.cliente_id, l.direcao, l.criado_em
        FROM carniel_conversa_log l
        WHERE l.criado_em > now() - interval '30 minutes'
          AND l.direcao IN ('CLIENTE', 'BOT', 'EQUIPE')
        ORDER BY l.tel8, l.id DESC
    ), pend AS (
        -- mensagens do cliente ainda sem resposta e ainda não avisadas, que pedem atenção
        SELECT l.id, l.tel8, l.texto AS msg, l.criado_em, k.classe,
               max(l.id) OVER (PARTITION BY l.tel8) AS marca_id
        FROM ult u
        JOIN carniel_conversa_log l ON l.tel8 = u.tel8 AND l.direcao = 'CLIENTE'
        CROSS JOIN LATERAL (SELECT carniel_msg_classe(l.texto) AS classe) k
        WHERE u.direcao = 'CLIENTE'
          AND u.criado_em < now() - interval '2 minutes'
          AND l.criado_em > now() - interval '30 minutes'
          AND left(l.texto, 1) <> '['
          AND l.criado_em > COALESCE((SELECT max(e.ate) FROM carniel_conversa_encerrada e
                                       WHERE e.tel8 = l.tel8), '-infinity'::timestamptz)
          AND k.classe <> 'SILENCIO'
          AND l.id > COALESCE((SELECT max(s.id) FROM carniel_conversa_log s
                                WHERE s.tel8 = l.tel8 AND s.direcao IN ('BOT', 'EQUIPE')), 0)
          AND l.id > COALESCE((SELECT max(a.log_id) FROM carniel_alerta_sem_resposta a
                                 JOIN carniel_conversa_log s ON s.id = a.log_id
                                WHERE s.tel8 = l.tel8), 0)
    ), melhor AS (
        SELECT DISTINCT ON (tel8) *
        FROM pend
        ORDER BY tel8, CASE classe WHEN 'URGENTE' THEN 1 WHEN 'NORMAL' THEN 2 ELSE 3 END, id DESC
    ), alvo AS (
        SELECT m.marca_id, m.classe, u.cliente_id, m.msg, m.criado_em, u.criado_em AS ult_em,
               c.nome, c.telefone_whatsapp AS fone,
               EXISTS (SELECT 1 FROM carniel_atendimentos t
                        WHERE t.cliente_id = u.cliente_id
                          AND t.data_atendimento = (now() AT TIME ZONE 'America/Sao_Paulo')::date
                          AND t.atendimento_humano IS TRUE) AS humano
        FROM melhor m
        JOIN ult u ON u.tel8 = m.tel8
        JOIN carniel_clientes c ON c.id = u.cliente_id
        WHERE (m.classe <> 'SAUDACAO' OR m.criado_em < now() - interval '10 minutes')
          AND NOT EXISTS (SELECT 1 FROM carniel_usuarios x
                          WHERE x.ativo AND right(regexp_replace(x.telefone_whatsapp, '\D', '', 'g'), 8) = u.tel8)
    ), marca AS (
        INSERT INTO carniel_alerta_sem_resposta (log_id)
        SELECT marca_id FROM alvo
         WHERE NOT humano OR ult_em < now() - interval '5 minutes'
        ON CONFLICT DO NOTHING
        RETURNING log_id
    )
    SELECT v_grupo::text,
           concat_ws(E'\n',
               CASE WHEN a.classe = 'URGENTE' THEN '🔴 *URGENTE* · ' ELSE '⚠️ ' END
                   || '*' || COALESCE(NULLIF(a.nome, ''), 'Cliente') || '* mandou "' || left(a.msg, 80) || '" às '
                   || to_char(a.criado_em AT TIME ZONE 'America/Sao_Paulo', 'HH24:MI')
                   || CASE WHEN a.humano THEN ' e ninguém da equipe respondeu.' ELSE ' e ninguém respondeu.' END,
               (SELECT 'Pedido aberto: ' || string_agg(COALESCE(NULLIF(i->>'quantidade', ''), '1') || 'x ' || (i->>'produto'), ', ')
                  FROM carniel_pedidos p, jsonb_array_elements(p.itens_pedido) i
                 WHERE p.id = (SELECT max(p2.id) FROM carniel_pedidos p2
                                WHERE p2.cliente_id = a.cliente_id AND p2.status = 'ABERTO' AND p2.origem IS NULL)),
               '',
               'Fale com o cliente: ' || regexp_replace(a.fone, '\D', '', 'g')
           )::text
    FROM alvo a
    JOIN marca m ON m.log_id = a.marca_id;
END;
$function$;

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
    SELECT tel8, telefone, 'CLIENTE'::text AS dir, tipo, texto, criado_em AS ts
      FROM carniel_conversa_log WHERE direcao = 'CLIENTE' AND COALESCE(tel8,'') <> ''
    UNION ALL
    SELECT tel8, telefone, CASE origem WHEN 'GERENTE' THEN 'EQUIPE' ELSE 'BOT' END, tipo, texto, COALESCE(msg_em, criado_em)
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
    SELECT b.tel8, b.telefone, nm.nome, b.ult_ts, b.ult_dir, b.ult_tipo, b.ult_texto,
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
                       'resumo', left(regexp_replace(carniel_resumo_msg(l.ult_tipo, l.ult_texto), '\s+', ' ', 'g'), 90),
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
    SELECT telefone, 'CLIENTE'::text AS dir, tipo, texto, criado_em AS ts
      FROM carniel_conversa_log WHERE direcao = 'CLIENTE' AND tel8 = v_t8
    UNION ALL
    SELECT telefone, CASE origem WHEN 'GERENTE' THEN 'EQUIPE' ELSE 'BOT' END, tipo, texto, COALESCE(msg_em, criado_em)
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
              'texto', left(carniel_resumo_msg(u.tipo, u.texto), 1500)) ORDER BY u.ts) FROM ult u), '[]'::jsonb)
  ) INTO r;
  RETURN r;
END
$function$;

CREATE OR REPLACE FUNCTION gerencial_encerrar_conversa_carniel(p_token text, p_tel8 text, p_ts bigint)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
DECLARE
  v_user text := gerencial_usuario_carniel(p_token);
  v_t8   text := right(regexp_replace(COALESCE(p_tel8,''),'\D','','g'), 8);
  v_ate  timestamptz;
  v_cli  carniel_conversa_log%ROWTYPE;
  v_msg  text;
  v_id   bigint;
BEGIN
  IF v_user IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;
  IF length(v_t8) < 8 THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;
  -- Encerra só até a mensagem que estava na tela: o que chegar depois continua aparecendo
  v_ate := CASE WHEN COALESCE(p_ts,0) > 0 THEN LEAST(to_timestamp(p_ts + 1), now()) ELSE now() END;

  PERFORM pg_advisory_xact_lock(hashtext('enc-' || v_t8));

  SELECT * INTO v_cli FROM carniel_conversa_log
   WHERE tel8 = v_t8 AND direcao = 'CLIENTE' AND criado_em <= v_ate
   ORDER BY criado_em DESC, id DESC LIMIT 1;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_conversa');
  END IF;

  -- Joinha só se a última palavra foi do cliente, é recente e ainda não recebeu
  IF COALESCE(v_cli.msg_id,'') <> '' AND COALESCE(v_cli.telefone,'') ~ '^55[0-9]{10,11}$'
     AND v_cli.criado_em > now() - interval '48 hours'
     AND NOT EXISTS (SELECT 1 FROM carniel_conversa_gerente g
                      WHERE g.tel8 = v_t8 AND COALESCE(g.msg_em, g.criado_em) > v_cli.criado_em
                        AND COALESCE(g.msg_em, g.criado_em) <= v_ate)
     AND NOT EXISTS (SELECT 1 FROM carniel_conversa_encerrada e
                      WHERE e.msg_id = v_cli.msg_id AND e.joinha IN ('ENVIADO','ENVIANDO')
                        AND (e.joinha = 'ENVIADO' OR e.criado_em > now() - interval '60 seconds')) THEN
    v_msg := v_cli.msg_id;
  END IF;

  INSERT INTO carniel_conversa_encerrada (tel8, telefone, ate, msg_id, usuario, joinha)
  VALUES (v_t8, v_cli.telefone, v_ate, v_msg, v_user, CASE WHEN v_msg IS NULL THEN 'NAO' ELSE 'ENVIANDO' END)
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('ok', true, 'reagir', v_msg IS NOT NULL, 'id', v_id,
                            'telefone', v_cli.telefone, 'msg_id', v_msg);
END
$fn$;

CREATE OR REPLACE FUNCTION gerencial_encerrar_confirmar_carniel(p_id bigint, p_ok boolean, p_erro text)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
BEGIN
  UPDATE carniel_conversa_encerrada
     SET joinha = CASE WHEN COALESCE(p_ok,false) THEN 'ENVIADO' ELSE 'ERRO' END,
         erro = CASE WHEN COALESCE(p_ok,false) THEN NULL ELSE left(COALESCE(p_erro,''), 300) END
   WHERE id = p_id;
  RETURN jsonb_build_object('ok', true, 'joinha', COALESCE(p_ok,false));
END
$fn$;

COMMIT;

SELECT t AS frase, carniel_msg_classe(t) AS classe
  FROM unnest(ARRAY['Eu que agradeço','Brigadão','Obrigado por avisar 👍','Obrigado vocês pelo atendimento',
                    'Bom dia, hoje não manda as marmitas, obrigada']) AS t;
