-- 44: alerta "cliente sem resposta" com menos ruído + mesma regra na bolinha.
-- Pode rodar mais de uma vez. Não altera dados nem o n8n.
BEGIN;

-- Classifica o texto do cliente: SILENCIO | SAUDACAO | URGENTE | NORMAL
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
    v_agr  := w ~ '\m(obrigad[a-z]*|brigad[oa]s?|obg[a-z]*|obri|valeu|vlw)\M';

    -- tira expressões e palavras que não pedem nada; se não sobrar nada, é só cortesia
    v_resto := regexp_replace(w, '\m(bom dia|boa tarde|boa noite|(tudo|td) (bem|bm|certo|bom)|ta bom|de nada|bom (almoco|trabalho|final de semana|fim de semana)|deus abencoe)\M', ' ', 'g');
    v_resto := regexp_replace(v_resto, '\m(oi|oie|ola|opa|eai|obrigad[a-z]*|brigad[oa]s?|obg[a-z]*|obri|valeu|vlw|ok|okay|okey|blz|beleza|certo|show|top|combinado|tmj|ta|joia|perfeito|imagina|igualmente|otimo|otima|legal|amem|entao|ah|aham|uhum|isso|mesmo|muito|vc|vcs|voce|voces|tb|tambem|pra|k|(ha|he|hi)+h?|(rs)+)\M', ' ', 'g');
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

-- bolinha / "aguardando" na tela de Atendimento: mesma regra (troca só essa condição)
DO $do$
DECLARE
    d text;
    ini int;
    fim int;
    ancora text := 'WHEN b.ult_dir = ''CLIENTE'' AND COALESCE(b.ult_tipo,'''') <> ''stickerMessage''';
    final  text := 'THEN ''aguardando''';
    nova   text := $n$WHEN b.ult_dir = 'CLIENTE'
                  AND EXISTS (SELECT 1 FROM rec r2
                               WHERE r2.tel8 = b.tel8 AND r2.dir = 'CLIENTE'
                                 AND r2.ts > COALESCE(b.ult_saida, '-infinity'::timestamptz)
                                 AND r2.ts > now() - interval '24 hours'
                                 AND COALESCE(r2.tipo,'') <> 'stickerMessage'
                                 AND NOT (COALESCE(r2.tipo,'') IN ('conversation','extendedTextMessage')
                                          AND carniel_msg_classe(r2.texto) = 'SILENCIO'))
               $n$;
BEGIN
    SELECT pg_get_functiondef(oid) INTO STRICT d FROM pg_proc
     WHERE proname = 'gerencial_atendimentos_carniel' AND pronamespace = 'public'::regnamespace;
    IF position('carniel_msg_classe' IN d) > 0 THEN
        RAISE NOTICE 'bolinha já ajustada';
        RETURN;
    END IF;
    ini := position(ancora IN d);
    IF ini = 0 THEN RAISE EXCEPTION 'âncora não encontrada; nada foi alterado'; END IF;
    fim := position(final IN substr(d, ini));
    IF fim = 0 OR fim > 700 THEN RAISE EXCEPTION 'fim da condição não encontrado; nada foi alterado'; END IF;
    EXECUTE substr(d, 1, ini - 1) || nova || substr(d, ini + fim - 1);
END;
$do$;

COMMIT;

SELECT 'OK' AS resultado,
       carniel_msg_classe('Cancela as marmitas hj') AS urgente,
       carniel_msg_classe('Booom Diaaa') AS saudacao,
       carniel_msg_classe('Kkkkk') AS silencio;
