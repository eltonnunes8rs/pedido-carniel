-- SQL 59: guarda o nome do WhatsApp (push name) de quem NÃO tem cadastro
-- e devolve esse nome (campo "push") na lista de atendimentos e na conversa.
-- Cliente cadastrado não muda. Pode rodar mais de uma vez.
-- Rodar no n8n: node "Execute a SQL query2", campo Query. Depois responder "rodei".

CREATE TABLE IF NOT EXISTS carniel_contato_push (
  tel8          text PRIMARY KEY,
  telefone      text,
  nome_push     text NOT NULL,
  atualizado_em timestamptz NOT NULL DEFAULT now()
);

-- Usada pelo fluxo (depois das 14h) a cada mensagem que chega.
CREATE OR REPLACE FUNCTION gravar_push_carniel(p_telefone text, p_nome text)
RETURNS void LANGUAGE plpgsql AS $f$
DECLARE
  v_t8 text := right(regexp_replace(COALESCE(p_telefone,''),'\D','','g'), 8);
  v_n  text := NULLIF(btrim(COALESCE(p_nome,'')), '');
BEGIN
  IF length(v_t8) < 8 OR v_n IS NULL THEN RETURN; END IF;
  INSERT INTO carniel_contato_push (tel8, telefone, nome_push)
  VALUES (v_t8, regexp_replace(p_telefone,'\D','','g'), left(v_n, 100))
  ON CONFLICT (tel8) DO UPDATE
    SET nome_push = EXCLUDED.nome_push, telefone = EXCLUDED.telefone, atualizado_em = now();
END $f$;

-- Lista: acrescenta 'push' logo depois de 'nome' (só a linha do jsonb muda).
DO $do$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p WHERE p.proname = 'gerencial_atendimentos_carniel';
  IF d IS NULL THEN RAISE EXCEPTION 'função da lista não encontrada'; END IF;
  IF position('carniel_contato_push' IN d) = 0 THEN
    d := replace(d,
      $a$'nome', NULLIF(btrim(COALESCE(l.nome,'')), ''),$a$,
      $a$'nome', NULLIF(btrim(COALESCE(l.nome,'')), ''),
                       'push', CASE WHEN NULLIF(btrim(COALESCE(l.nome,'')), '') IS NULL
                                    THEN (SELECT cp.nome_push FROM carniel_contato_push cp WHERE cp.tel8 = l.tel8) END,$a$);
    IF position('carniel_contato_push' IN d) = 0 THEN RAISE EXCEPTION 'trecho da lista não encontrado'; END IF;
    EXECUTE d;
  END IF;
END $do$;

-- Conversa: acrescenta 'push' (só quando não há cadastro).
DO $do$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p WHERE p.proname = 'gerencial_conversa_carniel';
  IF d IS NULL THEN RAISE EXCEPTION 'função da conversa não encontrada'; END IF;
  IF position('carniel_contato_push' IN d) = 0 THEN
    d := replace(d,
      $a$'tel8', v_t8,$a$,
      $a$'tel8', v_t8,
    'push', CASE WHEN NOT EXISTS (SELECT 1 FROM cli)
                 THEN (SELECT cp.nome_push FROM carniel_contato_push cp WHERE cp.tel8 = v_t8) END,$a$);
    IF position('carniel_contato_push' IN d) = 0 THEN RAISE EXCEPTION 'trecho da conversa não encontrado'; END IF;
    EXECUTE d;
  END IF;
END $do$;

SELECT 'PASSO_59_OK' AS resultado,
       position('carniel_contato_push' IN pg_get_functiondef('gerencial_atendimentos_carniel(text,integer,text)'::regprocedure)) > 0 AS lista_ok,
       position('carniel_contato_push' IN pg_get_functiondef('gerencial_conversa_carniel(text,text,integer)'::regprocedure)) > 0 AS conversa_ok;
