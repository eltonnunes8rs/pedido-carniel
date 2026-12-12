-- SQL 62: cadastra sozinho (a cada 10 min, por um fluxo novo) quem escreveu no WhatsApp, não tem cadastro
-- e tem nome do WhatsApp (push name) gravado. Não roda no meio da conversa: só cadastra quem ficou
-- 5 minutos sem escrever, para nunca disputar com o robô na hora de gravar o cliente.
-- Pode rodar mais de uma vez. Rodar no n8n: node "Execute a SQL query2", campo Query. Depois responder "rodei".

CREATE OR REPLACE FUNCTION cadastrar_clientes_push_carniel() RETURNS integer
LANGUAGE plpgsql AS $f$
DECLARE
  r      record;
  v_nome text;
  v_tel  text;
  v_id   integer;
  v_qtd  integer;
  v_novos integer := 0;
BEGIN
  FOR r IN
    SELECT cp.tel8, regexp_replace(COALESCE(cp.telefone,''),'\D','','g') AS dig, cp.nome_push
      FROM carniel_contato_push cp
     WHERE NOT EXISTS (SELECT 1 FROM carniel_clientes c
                        WHERE right(regexp_replace(COALESCE(c.telefone_whatsapp,''),'\D','','g'),8) = cp.tel8)
       AND NOT EXISTS (SELECT 1 FROM carniel_usuarios u
                        WHERE right(regexp_replace(COALESCE(u.telefone_whatsapp,''),'\D','','g'),8) = cp.tel8)
       AND NOT EXISTS (SELECT 1 FROM carniel_conversa_log l
                        WHERE l.tel8 = cp.tel8 AND l.direcao = 'CLIENTE'
                          AND l.criado_em > now() - interval '5 minutes')
     ORDER BY cp.atualizado_em
     LIMIT 50
  LOOP
    IF length(r.dig) < 10 OR length(r.dig) > 13 THEN CONTINUE; END IF;

    -- só letras, espaços, ponto, apóstrofo e hífen (tira emoji e símbolos)
    v_nome := btrim(regexp_replace(regexp_replace(COALESCE(r.nome_push,''), '[^A-Za-zÀ-ÿ ''.-]', '', 'g'), '\s+', ' ', 'g'));
    IF length(regexp_replace(v_nome, '[^A-Za-zÀ-ÿ]', '', 'g')) < 2 THEN CONTINUE; END IF;
    IF v_nome = upper(v_nome) OR v_nome = lower(v_nome) THEN v_nome := initcap(v_nome); END IF;
    v_nome := left(v_nome, 100);

    v_tel := CASE WHEN length(r.dig) IN (10, 11) THEN '55' || r.dig ELSE r.dig END;

    -- cadastrado só pelo nome (sem telefone): junta, se for um só
    SELECT count(*), min(c.id) INTO v_qtd, v_id FROM carniel_clientes c
     WHERE c.telefone_whatsapp IS NULL
       AND normalizar_nome_carniel(COALESCE(c.nome, '')) = normalizar_nome_carniel(v_nome);
    IF v_qtd = 1 THEN
      UPDATE carniel_clientes SET telefone_whatsapp = v_tel WHERE id = v_id AND telefone_whatsapp IS NULL;
      v_novos := v_novos + 1;
    ELSE
      INSERT INTO carniel_clientes (telefone_whatsapp, nome) VALUES (v_tel, v_nome)
      ON CONFLICT (telefone_whatsapp) DO NOTHING;
      IF FOUND THEN v_novos := v_novos + 1; END IF;
    END IF;
  END LOOP;
  RETURN v_novos;
END $f$;

SELECT 'PASSO_62_OK' AS resultado,
       to_regprocedure('cadastrar_clientes_push_carniel()') IS NOT NULL AS funcao_ok;
