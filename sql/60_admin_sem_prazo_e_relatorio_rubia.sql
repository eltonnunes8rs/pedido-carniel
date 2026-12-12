-- SQL 60: (1) login do ADMINISTRADOR sem prazo para expirar; (2) Rúbia recebe o relatório diário também.
-- Pode rodar mais de uma vez. Rodar no n8n: node "Execute a SQL query2", campo Query. Depois responder "rodei".

-- (1a) Remove o limite de 7 dias da sessão gerencial. Continua exigindo: usuário ativo e perfil ADMIN.
--      Para cortar o acesso de alguém: marcar o usuário como inativo (carniel_usuarios.ativo = false).
CREATE OR REPLACE FUNCTION public.gerencial_usuario_carniel(p_token text)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
  SELECT u.nome::text
    FROM app_sessao_carniel(p_token) s
    JOIN carniel_usuarios u
      ON right(regexp_replace(u.telefone_whatsapp,'\D','','g'),8) = right(regexp_replace(COALESCE(s.r_tel,''),'\D','','g'),8)
   WHERE s.r_ok AND u.ativo AND upper(u.perfil) = 'ADMIN'
   LIMIT 1
$function$;

-- (1b) Novas sessões de telefone ADMIN ativo: vencimento em 10 anos (os demais seguem 60 dias).
DO $do$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p WHERE p.proname = 'app_validar_codigo_carniel';
  IF d IS NULL THEN RAISE EXCEPTION 'função de login não encontrada'; END IF;
  IF position('SQL 60' IN d) = 0 THEN
    d := replace(d,
      $a$now() + interval '60 days'$a$,
      $a$now() + CASE WHEN EXISTS (SELECT 1 FROM carniel_usuarios u  -- SQL 60: admin sem prazo
                                     WHERE u.ativo AND upper(u.perfil) = 'ADMIN'
                                       AND right(regexp_replace(COALESCE(u.telefone_whatsapp,''),'\D','','g'),8) = v_t8)
                      THEN interval '3650 days' ELSE interval '60 days' END$a$);
    IF position('SQL 60' IN d) = 0 THEN RAISE EXCEPTION 'trecho do vencimento não encontrado'; END IF;
    EXECUTE d;
  END IF;
END $do$;

-- (1c) Sessões de admin que já existem hoje também ficam sem prazo.
UPDATE carniel_app_sessoes s
   SET expira_em = now() + interval '3650 days'
 WHERE s.ativo
   AND right(regexp_replace(COALESCE(s.tel,''),'\D','','g'),8) IN
       (SELECT right(regexp_replace(COALESCE(u.telefone_whatsapp,''),'\D','','g'),8)
          FROM carniel_usuarios u WHERE u.ativo AND upper(u.perfil) = 'ADMIN');

-- (2) Relatório diário (14:00): além do número de sempre (whatsapp_alertas), manda a mesma mensagem para a Rúbia.
--     O fluxo já envia uma mensagem por linha devolvida, então não precisa mexer no n8n.
DO $do$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p WHERE p.proname = 'relatorio_dia_carniel';
  IF d IS NULL THEN RAISE EXCEPTION 'função do relatório não encontrada'; END IF;
  IF position('SQL 60' IN d) = 0 THEN
    d := replace(d,
$a$  texto := t;
  RETURN NEXT;
END;$a$,
$a$  texto := t;
  RETURN NEXT;
  -- SQL 60: a Rúbia recebe o mesmo relatório
  FOR destino IN
    SELECT regexp_replace(u.telefone_whatsapp,'\D','','g') FROM carniel_usuarios u
     WHERE u.id = 4 AND u.ativo
       AND regexp_replace(u.telefone_whatsapp,'\D','','g') <> COALESCE(v_dest,'')
  LOOP
    texto := t;
    RETURN NEXT;
  END LOOP;
END;$a$);
    IF position('SQL 60' IN d) = 0 THEN RAISE EXCEPTION 'trecho final do relatório não encontrado'; END IF;
    EXECUTE d;
  END IF;
END $do$;

SELECT 'PASSO_60_OK' AS resultado,
       position('3650' IN pg_get_functiondef('app_validar_codigo_carniel(text,text)'::regprocedure)) > 0 AS login_novo_ok,
       position('7 days' IN pg_get_functiondef('gerencial_usuario_carniel(text)'::regprocedure)) = 0 AS sem_limite_7d,
       position('SQL 60' IN pg_get_functiondef('relatorio_dia_carniel(date)'::regprocedure)) > 0 AS relatorio_ok,
       (SELECT count(*) FROM carniel_app_sessoes WHERE ativo AND expira_em > now() + interval '1000 days') AS sessoes_admin_sem_prazo,
       (SELECT count(*) FROM relatorio_dia_carniel(CURRENT_DATE)) AS linhas_do_relatorio_hoje;
