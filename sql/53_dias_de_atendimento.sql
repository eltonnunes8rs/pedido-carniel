-- ============================================================
-- SQL_53 — Configurações: escolher os dias de atendimento (app Gerencial)
--   - nova chave dias_fechados_semana (0=domingo ... 6=sábado) na tela de Configurações
--   - o horário (abre/fecha/entrega até) continua o mesmo para todos os dias abertos
-- Não apaga nada. Seguro para rodar de novo.
-- ============================================================
BEGIN;

CREATE OR REPLACE FUNCTION dias_fechados_txt_carniel(p text)
RETURNS text
LANGUAGE sql IMMUTABLE
AS $fn$
  SELECT COALESCE(NULLIF(string_agg((ARRAY['domingo','segunda','terça','quarta','quinta','sexta','sábado'])[x::int + 1], ', ' ORDER BY x::int), ''), 'nenhum (abre todos os dias)')
    FROM unnest(string_to_array(replace(COALESCE(p,''), ' ', ''), ',')) x
   WHERE x ~ '^[0-6]$'
$fn$;

CREATE OR REPLACE FUNCTION gerencial_config_ler_carniel(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
DECLARE quem text; v jsonb;
BEGIN
  quem := gerencial_usuario_carniel(p_token);
  IF quem IS NULL THEN RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao'); END IF;
  SELECT COALESCE(jsonb_object_agg(c.chave, c.valor), '{}'::jsonb) INTO v
    FROM carniel_config c
   WHERE c.chave IN ('bot_modo','bot_pedido_modo','lembrete_pedido_ativo','lembrete_pedido_min','lembrete2_min',
                     'fixos_segurar','fixos_lembrete_min','horario_abre','horario_fecha','entrega_ate',
                     'pizza_entrega_a_partir','taxa_entrega','preco_talher','dias_fechados_semana');
  RETURN jsonb_build_object('ok', true, 'itens', v);
END
$fn$;

CREATE OR REPLACE FUNCTION gerencial_config_salvar_carniel(p_token text, p_chave text, p_valor text)
RETURNS jsonb
LANGUAGE plpgsql
AS $fn$
DECLARE quem text; k text; val text; antes text; rot text; ok boolean := false;
BEGIN
  quem := gerencial_usuario_carniel(p_token);
  IF quem IS NULL THEN RETURN jsonb_build_object('ok', false, 'erro', 'sem_permissao'); END IF;
  k := lower(btrim(COALESCE(p_chave,'')));
  val := btrim(COALESCE(p_valor,''));

  IF k = 'bot_modo' THEN rot := 'Robô responde clientes'; val := upper(val); ok := val IN ('NENHUM','LISTA','TODOS');
  ELSIF k = 'bot_pedido_modo' THEN rot := 'Pedido pelo WhatsApp'; val := upper(val); ok := val IN ('LIVRE','SITE');
  ELSIF k = 'lembrete_pedido_ativo' THEN rot := 'Lembrete de pedido'; val := upper(val); ok := val IN ('SIM','NAO');
  ELSIF k = 'fixos_segurar' THEN rot := 'Segurar pedidos fixos'; val := upper(val); ok := val IN ('SIM','NAO');
  ELSIF k = 'dias_fechados_semana' THEN
    rot := 'Dias sem atendimento';
    val := replace(val, ' ', '');
    ok := val ~ '^([0-6](,[0-6])*)?$';
    IF ok THEN
      val := COALESCE((SELECT string_agg(DISTINCT x, ',' ORDER BY x) FROM unnest(string_to_array(val, ',')) x WHERE x <> ''), '');
      ok := COALESCE(array_length(string_to_array(val, ','), 1), 0) < 7;   -- pelo menos 1 dia aberto
    END IF;
  ELSIF k IN ('horario_abre','horario_fecha','entrega_ate','pizza_entrega_a_partir') THEN
    rot := CASE k WHEN 'horario_abre' THEN 'Abre às' WHEN 'horario_fecha' THEN 'Fecha às'
                  WHEN 'entrega_ate' THEN 'Entrega até' ELSE 'Entrega de pizza a partir de' END;
    ok := val ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$';
  ELSIF k IN ('taxa_entrega','preco_talher') THEN
    rot := CASE k WHEN 'taxa_entrega' THEN 'Taxa de entrega (R$)' ELSE 'Preço do talher (R$)' END;
    val := replace(val, ',', '.');
    ok := val ~ '^[0-9]{1,3}(\.[0-9]{1,2})?$';
    IF ok THEN val := to_char(val::numeric, 'FM990.00'); END IF;
  ELSIF k IN ('lembrete_pedido_min','lembrete2_min','fixos_lembrete_min') THEN
    rot := CASE k WHEN 'lembrete_pedido_min' THEN 'Lembrete de pedido (minutos)' WHEN 'lembrete2_min' THEN '2º lembrete (minutos)' ELSE 'Lembrete dos fixos (minutos)' END;
    ok := val ~ '^[0-9]{1,3}$' AND val::int BETWEEN 1 AND 240;
    IF ok THEN val := val::int::text; END IF;
  ELSE
    RETURN jsonb_build_object('ok', false, 'erro', 'chave_invalida');
  END IF;
  IF NOT ok THEN RETURN jsonb_build_object('ok', false, 'erro', 'valor_invalido'); END IF;

  SELECT valor INTO antes FROM carniel_config WHERE chave = k;
  IF antes IS NOT DISTINCT FROM val THEN
    RETURN jsonb_build_object('ok', true, 'mudou', false, 'chave', k, 'valor', val, 'rotulo', rot);
  END IF;
  INSERT INTO carniel_config (chave, valor) VALUES (k, val)
  ON CONFLICT (chave) DO UPDATE SET valor = EXCLUDED.valor, data_atualizacao = now();
  IF k = 'dias_fechados_semana' THEN
    -- o aviso no grupo usa antes/valor: mostra os nomes dos dias; o app lê valor_cru
    RETURN jsonb_build_object('ok', true, 'mudou', true, 'chave', k, 'valor', 'sem atendimento: ' || dias_fechados_txt_carniel(val),
                              'valor_cru', val, 'antes', 'sem atendimento: ' || dias_fechados_txt_carniel(antes), 'rotulo', rot, 'por', quem);
  END IF;
  RETURN jsonb_build_object('ok', true, 'mudou', true, 'chave', k, 'valor', val, 'antes', COALESCE(antes,'—'), 'rotulo', rot, 'por', quem);
END
$fn$;

COMMIT;

SELECT valor AS dias_fechados_agora, dias_fechados_txt_carniel(valor) AS em_texto FROM carniel_config WHERE chave = 'dias_fechados_semana';
