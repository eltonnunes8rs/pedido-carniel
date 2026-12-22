-- SQL 70 (22/12/2026): a lista de Clientes/Acerto parava em 40. Passa a devolver todos; o app mostra 40 e "Mostrar mais 20".
DO $do$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef('public.gerencial_clientes_carniel(text,text)'::regprocedure) INTO d;
  IF d LIKE '%SQL 70%' THEN RETURN; END IF;
  IF (length(d) - length(replace(d, 'LIMIT 40)', ''))) / length('LIMIT 40)') <> 1 THEN
    RAISE EXCEPTION 'SQL 70: trecho LIMIT 40 não encontrado';
  END IF;
  d := replace(d, 'LIMIT 40)', E'LIMIT 2000)  -- VERSÃO 22/12/2026 (SQL 70)\n');
  EXECUTE d;
END
$do$;

SELECT 'PASSO_70_OK' AS passo,
       (SELECT pg_get_functiondef('public.gerencial_clientes_carniel(text,text)'::regprocedure) LIKE '%SQL 70%') AS funcao_ok;
