-- 47: texto do aviso PRONTA para entrega: "Avisamos quando sair para entrega."
-- Troca só essa frase. Pode rodar mais de uma vez.
DO $do$
DECLARE d text;
BEGIN
  SELECT pg_get_functiondef(oid) INTO STRICT d FROM pg_proc
   WHERE proname = 'cozinha_aviso_pegar_carniel' AND pronamespace = 'public'::regnamespace;
  IF position('Avisamos quando sair para entrega.' IN d) > 0 THEN RETURN; END IF;
  IF position('Agora é só aguardar a entrega.' IN d) = 0 THEN RAISE EXCEPTION 'frase não encontrada; nada foi alterado'; END IF;
  EXECUTE replace(d, 'Agora é só aguardar a entrega.', 'Avisamos quando sair para entrega.');
END;
$do$;
SELECT 'OK' AS resultado, position('Avisamos quando sair' IN prosrc) > 0 AS texto_novo FROM pg_proc WHERE proname = 'cozinha_aviso_pegar_carniel';
