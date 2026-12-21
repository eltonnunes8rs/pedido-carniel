-- SQL 64 (21/12/2026): Entregas sem a etapa "pronta" + cadastro de motoboy
--  1) O pedido aparece em Entregas assim que vai para a cozinha (não precisa mais marcar "pronta").
--  2) Tabela carniel_motoboys (separada de carniel_usuarios: motoboy NÃO vira "equipe" do robô nem recebe relatório).
--  3) Motoboy entra no app com o código do WhatsApp e só vê Entregas (marca SAIU, ENTREGUE e Voltar).
-- Pode rodar mais de uma vez. Rodar DEPOIS das 14:00. Node "Execute a SQL query2", campo Query. Depois responder "rodei".

CREATE TABLE IF NOT EXISTS carniel_motoboys (
  id serial PRIMARY KEY,
  nome varchar(100) NOT NULL,
  telefone_whatsapp varchar(30) NOT NULL,
  ativo boolean NOT NULL DEFAULT true,
  criado_em timestamptz NOT NULL DEFAULT now(),
  atualizado_em timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS carniel_motoboys_tel8
  ON carniel_motoboys ((right(regexp_replace(telefone_whatsapp, '\D', '', 'g'), 8)));

-- perfil de quem está logado: ADMIN, MOTOBOY ou nada
CREATE OR REPLACE FUNCTION gerencial_perfil_carniel(p_token text) RETURNS text
LANGUAGE sql AS $f$
  -- SQL 64 (21/12/2026)
  SELECT CASE
    WHEN gerencial_usuario_carniel(p_token) IS NOT NULL THEN 'ADMIN'
    WHEN EXISTS (
      SELECT 1 FROM app_sessao_carniel(p_token) s
        JOIN carniel_motoboys m
          ON m.ativo AND right(regexp_replace(m.telefone_whatsapp, '\D', '', 'g'), 8)
                       = right(regexp_replace(COALESCE(s.r_tel, ''), '\D', '', 'g'), 8)
       WHERE s.r_ok) THEN 'MOTOBOY'
  END
$f$;

-- nome de quem pode usar Entregas (admin ou motoboy)
CREATE OR REPLACE FUNCTION gerencial_entregador_carniel(p_token text) RETURNS text
LANGUAGE sql AS $f$
  -- SQL 64 (21/12/2026)
  SELECT COALESCE(
    gerencial_usuario_carniel(p_token),
    (SELECT m.nome::text FROM app_sessao_carniel(p_token) s
       JOIN carniel_motoboys m
         ON m.ativo AND right(regexp_replace(m.telefone_whatsapp, '\D', '', 'g'), 8)
                      = right(regexp_replace(COALESCE(s.r_tel, ''), '\D', '', 'g'), 8)
      WHERE s.r_ok LIMIT 1))
$f$;

-- cadastro de motoboy (só admin) e "quem sou eu" (admin ou motoboy)
CREATE OR REPLACE FUNCTION gerencial_motoboy_carniel(
  p_token text, p_acao text, p_id integer DEFAULT NULL, p_nome text DEFAULT NULL, p_tel text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $f$
-- SQL 64 (21/12/2026)
DECLARE
  v_perfil text := gerencial_perfil_carniel(p_token);
  v_tel text;
  v_t8 text;
  v_nome text;
  v_id integer;
BEGIN
  IF p_acao = 'eu' THEN
    IF v_perfil IS NULL THEN RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao'); END IF;
    RETURN jsonb_build_object('ok', true, 'perfil', v_perfil);
  END IF;

  IF v_perfil IS DISTINCT FROM 'ADMIN' THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;

  IF p_acao = 'listar' THEN
    RETURN jsonb_build_object('ok', true, 'lista', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('id', m.id, 'nome', m.nome, 'tel', m.telefone_whatsapp, 'ativo', m.ativo)
                       ORDER BY m.ativo DESC, m.nome)
        FROM carniel_motoboys m), '[]'::jsonb));
  END IF;

  IF p_acao = 'criar' THEN
    v_nome := btrim(regexp_replace(COALESCE(p_nome, ''), '\s+', ' ', 'g'));
    IF length(v_nome) < 2 THEN RETURN jsonb_build_object('ok', false, 'erro', 'nome_invalido'); END IF;
    v_tel := app_tel_limpo_carniel(p_tel);
    IF v_tel IS NULL THEN RETURN jsonb_build_object('ok', false, 'erro', 'telefone_invalido'); END IF;
    v_t8 := right(v_tel, 8);
    IF EXISTS (SELECT 1 FROM carniel_usuarios u
                WHERE u.ativo AND right(regexp_replace(u.telefone_whatsapp, '\D', '', 'g'), 8) = v_t8) THEN
      RETURN jsonb_build_object('ok', false, 'erro', 'ja_e_admin');
    END IF;
    SELECT m.id INTO v_id FROM carniel_motoboys m
     WHERE right(regexp_replace(m.telefone_whatsapp, '\D', '', 'g'), 8) = v_t8;
    IF v_id IS NOT NULL THEN
      IF EXISTS (SELECT 1 FROM carniel_motoboys WHERE id = v_id AND ativo) THEN
        RETURN jsonb_build_object('ok', false, 'erro', 'ja_existe');
      END IF;
      UPDATE carniel_motoboys SET ativo = true, nome = left(v_nome, 100), atualizado_em = now() WHERE id = v_id;
    ELSE
      INSERT INTO carniel_motoboys (nome, telefone_whatsapp) VALUES (left(v_nome, 100), v_tel) RETURNING id INTO v_id;
    END IF;
    RETURN jsonb_build_object('ok', true, 'id', v_id);
  END IF;

  IF p_acao IN ('ativar', 'desativar') THEN
    UPDATE carniel_motoboys SET ativo = (p_acao = 'ativar'), atualizado_em = now() WHERE id = p_id;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'erro', 'nao_existe'); END IF;
    RETURN jsonb_build_object('ok', true);
  END IF;

  RETURN jsonb_build_object('ok', false, 'erro', 'chave_invalida');
END
$f$;

-- Entregas: todo pedido finalizado do dia vale como "pronto"; motoboy não vê retirada
DO $$
DECLARE
  d text;
  n int;
  a text[];
BEGIN
  d := pg_get_functiondef('gerencial_cozinha_carniel(text)'::regprocedure);
  IF position('SQL 64' in d) > 0 THEN
    RAISE NOTICE 'gerencial_cozinha_carniel: SQL 64 ja aplicado';
  ELSE
    FOREACH a SLICE 1 IN ARRAY ARRAY[
      ARRAY['IF gerencial_usuario_carniel(p_token) IS NULL THEN',
            E'-- SQL 64 (21/12/2026): admin ou motoboy; pedido finalizado já vale como pronto\n  IF gerencial_entregador_carniel(p_token) IS NULL THEN'],
      ARRAY['(e.pronta_em IS NOT NULL AND p.reimpressao_em > e.pronta_em) AS alterado', 'false AS alterado'],
      ARRAY['(pronta_em IS NOT NULL AND NOT COALESCE(alterado, false)) AS pronta', 'true AS pronta'],
      ARRAY['jsonb_agg(o ORDER BY pronta_em, id) FILTER (WHERE pronta AND saiu_em IS NULL', 'jsonb_agg(o ORDER BY data_finalizacao, id) FILTER (WHERE pronta AND saiu_em IS NULL'],
      ARRAY['ORDER BY COALESCE(chamado_em, pronta_em), id)', 'ORDER BY COALESCE(chamado_em, data_finalizacao), id)'],
      ARRAY[E'  RETURN r;\nEND', E'  IF gerencial_perfil_carniel(p_token) = ''MOTOBOY'' THEN r := jsonb_set(r, ''{retirada}'', ''[]''::jsonb); END IF;\n  RETURN r;\nEND']
    ] LOOP
      n := (length(d) - length(replace(d, a[1], ''))) / length(a[1]);
      IF n <> 1 THEN RAISE EXCEPTION 'gerencial_cozinha_carniel: ancora nao encontrada 1 vez: %', left(a[1], 60); END IF;
      d := replace(d, a[1], a[2]);
    END LOOP;
    EXECUTE d;
  END IF;

  d := pg_get_functiondef('gerencial_cozinha_acao_carniel(text,text,integer,boolean)'::regprocedure);
  IF position('SQL 64' in d) > 0 THEN
    RAISE NOTICE 'gerencial_cozinha_acao_carniel: SQL 64 ja aplicado';
  ELSE
    FOREACH a SLICE 1 IN ARRAY ARRAY[
      ARRAY['v_nome text := gerencial_usuario_carniel(p_token);', 'v_nome text := gerencial_entregador_carniel(p_token);'],
      ARRAY['IF v_nome IS NULL THEN RETURN jsonb_build_object(''ok'', false, ''erro'', ''sem_permissao''); END IF;',
            E'IF v_nome IS NULL THEN RETURN jsonb_build_object(''ok'', false, ''erro'', ''sem_permissao''); END IF;\n  -- SQL 64 (21/12/2026): motoboy só marca saiu, entregue e voltar\n  IF COALESCE(p_acao, '''') NOT IN (''saiu'', ''entregue'', ''voltar'') AND gerencial_usuario_carniel(p_token) IS NULL THEN\n    RETURN jsonb_build_object(''ok'', false, ''erro'', ''sem_permissao'');\n  END IF;'],
      ARRAY['SELECT * INTO et FROM carniel_pedido_etapas WHERE pedido_id = p_pedido_id FOR UPDATE;',
            E'INSERT INTO carniel_pedido_etapas (pedido_id, pronta_em, pronta_por) VALUES (p_pedido_id, now(), ''automático'')\n  ON CONFLICT (pedido_id) DO UPDATE SET pronta_em = COALESCE(carniel_pedido_etapas.pronta_em, now()),\n                                        pronta_por = COALESCE(carniel_pedido_etapas.pronta_por, ''automático'');\n  SELECT * INTO et FROM carniel_pedido_etapas WHERE pedido_id = p_pedido_id FOR UPDATE;']
    ] LOOP
      n := (length(d) - length(replace(d, a[1], ''))) / length(a[1]);
      IF n <> 1 THEN RAISE EXCEPTION 'gerencial_cozinha_acao_carniel: ancora nao encontrada 1 vez: %', left(a[1], 60); END IF;
      d := replace(d, a[1], a[2]);
    END LOOP;
    EXECUTE d;
  END IF;
END $$;

SELECT 'PASSO_64_OK' AS resultado,
  (SELECT count(*) FROM carniel_motoboys) AS motoboys,
  position('SQL 64' in pg_get_functiondef('gerencial_cozinha_carniel(text)'::regprocedure)) > 0 AS entregas_ok,
  position('SQL 64' in pg_get_functiondef('gerencial_cozinha_acao_carniel(text,text,integer,boolean)'::regprocedure)) > 0 AS acoes_ok;
