-- 55: criar_configuracao_dia_carniel devolvia ID vazio quando o trigger trg_dia_config_meteoro trocava o tipo.
-- Causa (12/12/2026): o cardápio do grupo traz o grupo "Meteoro da Paixão – X-Salada". O trigger troca esse
-- tipo para MARMITA_METEORO ao gravar, mas a função buscava a configuração pelo tipo antigo, não achava,
-- e o lançamento automático parava com "Configuração do dia não encontrada ... ID: <NULL>".
-- Correção mínima: pegar o id da linha gravada (RETURNING) em vez de procurar pelo tipo. Mesma assinatura e mesma resposta.
CREATE OR REPLACE FUNCTION public.criar_configuracao_dia_carniel(p_data date, p_tipo character varying, p_nome character varying DEFAULT NULL::character varying, p_observacao text DEFAULT NULL::text)
 RETURNS TABLE(resultado_config_id integer, resultado_dia_id integer, resultado_data date, resultado_tipo character varying, resultado_nome character varying, resultado_ativo boolean, resultado_observacao text)
 LANGUAGE plpgsql
AS $function$
-- VERSÃO 12/12/2026 (Passo 55: id pelo RETURNING; antes: anterior ao Passo 137)

DECLARE
    v_dia_id INTEGER;
    v_tipo VARCHAR(30);
    v_cfg INTEGER;
BEGIN

    /*
     * Normaliza o tipo:
     * CARDAPIO, CARDÁPIO, cardápio, Cardápio
     * passam a ser CARDAPIO.
     */
    v_tipo := UPPER(TRIM(
        TRANSLATE(
            p_tipo,
            'ÁÀÃÂÄÉÈÊËÍÌÎÏÓÒÕÔÖÚÙÛÜÇ',
            'AAAAAEEEEIIIIOOOOOUUUUC'
        )
    ));

    -- Garante que o dia exista
    INSERT INTO CARNIEL_DIAS (
        data_dia
    )
    VALUES (
        p_data
    )
    ON CONFLICT (data_dia)
    DO NOTHING;

    -- Obtém o ID do dia
    SELECT d.id
    INTO v_dia_id
    FROM CARNIEL_DIAS AS d
    WHERE d.data_dia = p_data;

    -- Cria a configuração somente se ainda não existir (o id vem da linha gravada, já com o tipo que o trigger deixou)
    INSERT INTO CARNIEL_DIA_CONFIG (
        dia_id,
        tipo,
        nome,
        observacao
    )
    VALUES (
        v_dia_id,
        v_tipo,
        p_nome,
        p_observacao
    )
    ON CONFLICT (dia_id, tipo)
    DO NOTHING
    RETURNING CARNIEL_DIA_CONFIG.id INTO v_cfg;

    -- Já existia: procura pelo tipo
    IF v_cfg IS NULL THEN
        SELECT c.id INTO v_cfg
        FROM CARNIEL_DIA_CONFIG AS c
        WHERE c.dia_id = v_dia_id
          AND c.tipo = v_tipo;
    END IF;

    -- Retorna a configuração existente ou recém-criada
    RETURN QUERY
    SELECT
        c.id,
        c.dia_id,
        d.data_dia,
        c.tipo,
        c.nome,
        c.ativo,
        c.observacao
    FROM CARNIEL_DIA_CONFIG AS c
    INNER JOIN CARNIEL_DIAS AS d
        ON d.id = c.dia_id
    WHERE c.id = v_cfg;

END;
$function$;
