-- SQL 69 (22/12/2026): comandos Entrega / Retira na conversa do cliente (app).
-- Função: gerencial_pedido_tipo_carniel(token, pedido_id, tipo)  tipo = 'ENTREGA' ou 'RETIRADA'
-- Só mexe em pedido FINALIZADO de hoje. Retirada zera a taxa; Entrega sem taxa fica "frete a combinar".
CREATE OR REPLACE FUNCTION public.gerencial_pedido_tipo_carniel(p_token text, p_pedido_id integer, p_tipo text)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
-- VERSÃO 22/12/2026 (SQL 69)
DECLARE
  o      carniel_pedidos%ROWTYPE;
  v_tipo text := upper(btrim(COALESCE(p_tipo, '')));
BEGIN
  IF gerencial_usuario_carniel(p_token) IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao');
  END IF;
  IF v_tipo NOT IN ('ENTREGA', 'RETIRADA') THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'dados_invalidos');
  END IF;
  SELECT * INTO o FROM carniel_pedidos
   WHERE id = p_pedido_id AND status = 'FINALIZADO'
     AND (data_finalizacao AT TIME ZONE 'America/Sao_Paulo')::date = (now() AT TIME ZONE 'America/Sao_Paulo')::date
   FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'erro', 'pedido_nao_encontrado');
  END IF;
  IF v_tipo = 'RETIRADA' THEN
    UPDATE carniel_pedidos
       SET tipo_entrega = 'RETIRADA',
           valor_total = CASE WHEN COALESCE(taxa_entrega, 0) > 0 THEN COALESCE(valor_total, 0) - taxa_entrega ELSE valor_total END,
           taxa_entrega = 0, taxa_a_combinar = false
     WHERE id = o.id;
  ELSE
    UPDATE carniel_pedidos
       SET tipo_entrega = 'ENTREGA',
           taxa_a_combinar = CASE WHEN COALESCE(taxa_entrega, 0) = 0 THEN true ELSE taxa_a_combinar END
     WHERE id = o.id;
  END IF;
  RETURN jsonb_build_object('ok', true, 'tipo', v_tipo, 'numero', o.numero_preparo);
END
$function$;

SELECT 'PASSO_69_OK' AS passo,
       (SELECT pg_get_functiondef(p.oid) LIKE '%SQL 69%' FROM pg_proc p WHERE proname='gerencial_pedido_tipo_carniel') AS funcao_ok;
