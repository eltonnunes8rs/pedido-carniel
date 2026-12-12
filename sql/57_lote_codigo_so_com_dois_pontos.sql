-- 57: "Pedidos" + linha "2 sabadou" (sem nome) lançava no cliente nº 2 (Ketlen), em 12/12/2026.
-- Agora só vale como código do cliente o número com dois pontos ("744: 2 sabadou", como o app manda).
-- Número sem dois pontos vira aviso "falta o nome do cliente" e não lança nada. Nome por texto continua igual.
CREATE OR REPLACE FUNCTION public.pedido_lote_carniel(p_remetente text, p_dados jsonb)
 RETURNS TABLE(texto text)
 LANGUAGE plpgsql
AS $function$
-- VERSÃO 12/12/2026 (Passo 57: código só com dois pontos; antes: Passo 54)

DECLARE
    v_linha   text;
    r         record;
    v_cli     integer;
    v_cli_nome text;
    v_conta   boolean;
    v_num     integer;
    v_hoje    date := (NOW() AT TIME ZONE 'America/Sao_Paulo')::date;
    v_ok      text[] := '{}';
    v_vazio   text[] := '{}';
    v_desc    text[] := '{}';
    v_qtd     integer := 0;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM carniel_usuarios u
                   WHERE u.telefone_whatsapp = p_remetente AND u.perfil = 'ADMIN' AND u.ativo = TRUE) THEN
        RETURN QUERY SELECT '🔒 Só *administrador* lança pedido por aqui.'::text;
        RETURN;
    END IF;

    FOR v_linha IN SELECT btrim(x) FROM jsonb_array_elements_text(COALESCE(p_dados -> 'linhas', '[]'::jsonb)) x LOOP
        CONTINUE WHEN v_linha = '';
        -- cabeçalhos de lote: "1º", "2º lote", "lote 3"
        CONTINUE WHEN normalizar_nome_carniel(v_linha) ~ '^(\d{1,2}\s*[oa]?\s*(lote)?|lote\s*\d*)$';
        CONTINUE WHEN v_linha ~ '^\d{1,2}\s*[º°ª]\s*(lote)?\s*$';

        SELECT * INTO r FROM linha_lote_carniel(v_linha);
        CONTINUE WHEN r.nome IS NULL;

        IF r.nome = '' THEN
            v_vazio := v_vazio || v_linha;
            CONTINUE;
        END IF;
        IF jsonb_array_length(r.itens) = 0 THEN
            v_vazio := v_vazio || (r.nome || CASE WHEN r.observacao IS NOT NULL THEN ' (' || r.observacao || ')' ELSE '' END);
            CONTINUE;
        END IF;

        v_cli := NULL;
        -- Passo 54: "550: 1 m" -> o número é o código do cliente (vem do app)
        -- Passo 57: número SEM dois pontos ("2 sabadou") é quantidade, não cliente: falta o nome
        IF r.nome ~ '^\d{1,9}$' AND v_linha !~ '^[\s•*>]*\d{1,9}\s*:' THEN
            v_vazio := v_vazio || ('falta o nome do cliente: ' || v_linha);
            CONTINUE;
        END IF;
        IF r.nome ~ '^\d{1,9}$' THEN
            SELECT c.id, c.nome INTO v_cli, v_cli_nome
            FROM carniel_clientes c WHERE c.id = r.nome::integer;
            IF v_cli IS NULL THEN
                v_vazio := v_vazio || ('cliente de código ' || r.nome || ' não existe');
                CONTINUE;
            END IF;
        ELSE
            -- cliente: mesmo nome -> usa (se tiver mais de um, o do pedido mais recente); senão cria só com o nome
            SELECT c.id, c.nome INTO v_cli, v_cli_nome
            FROM carniel_clientes c
            WHERE normalizar_nome_carniel(COALESCE(c.nome, '')) = normalizar_nome_carniel(r.nome)
            ORDER BY c.data_ultimo_pedido DESC NULLS LAST, c.id DESC
            LIMIT 1;
            IF v_cli IS NULL THEN
                INSERT INTO carniel_clientes (telefone_whatsapp, nome) VALUES (NULL, r.nome)
                RETURNING id, nome INTO v_cli, v_cli_nome;
            END IF;
        END IF;

        SELECT COALESCE(c.convenio, FALSE)
               OR EXISTS (SELECT 1 FROM carniel_programados p WHERE p.cliente_id = c.id AND p.ativo AND p.data_unica IS NULL)
        INTO v_conta
        FROM carniel_clientes c WHERE c.id = v_cli;

        INSERT INTO carniel_contador_preparo (dia, ultimo)
        VALUES (v_hoje, 1)
        ON CONFLICT (dia) DO UPDATE SET ultimo = carniel_contador_preparo.ultimo + 1
        RETURNING ultimo INTO v_num;

        INSERT INTO carniel_pedidos (cliente_id, itens_pedido, valor_total, taxa_entrega, status, status_impressao,
                                     tentativas_impressao, data_finalizacao, numero_preparo, observacao,
                                     forma_pagamento, origem)
        VALUES (v_cli, r.itens, 0, 0, 'FINALIZADO', 'PENDENTE',
                0, NOW(), v_num, r.observacao,
                CASE WHEN v_conta THEN 'CONVENIO' ELSE NULL END, 'LOTE');

        UPDATE carniel_clientes c SET data_ultimo_pedido = NOW() WHERE c.id = v_cli;

        v_qtd := v_qtd + 1;
        v_ok := v_ok || format('*nº %s* %s — %s%s', v_num, v_cli_nome,
                               (SELECT string_agg(format('%s %s', i ->> 'quantidade', i ->> 'produto'), ', ')
                                FROM jsonb_array_elements(r.itens) i),
                               CASE WHEN r.observacao IS NOT NULL THEN E'\n   📝 ' || r.observacao ELSE '' END);
        IF r.desconhecidos IS NOT NULL THEN
            v_desc := v_desc || format('%s (%s)', r.desconhecidos, v_cli_nome);
        END IF;
    END LOOP;

    IF v_qtd = 0 AND array_length(v_vazio, 1) IS NULL THEN
        RETURN QUERY SELECT E'*Pedidos em lote* 🖨️\n\nMande *pedidos* e, embaixo, uma linha por cliente, como no caderno:\n\n*pedidos*\nDi - 1 sab\nBacana - 1G dif sem feijão\nGena - 3M + 3G\nCaca - 4 bifes (12:00)\n\nCada linha vira uma comanda e vai *direto* para a impressora.'::text;
        RETURN;
    END IF;

    RETURN QUERY SELECT
        CASE WHEN v_qtd = 0 THEN '⚠️ Nenhuma comanda foi impressa.'
             ELSE format(E'🖨️ *%s %s para a cozinha:*\n\n%s', v_qtd,
                         CASE WHEN v_qtd = 1 THEN 'comanda foi' ELSE 'comandas foram' END,
                         array_to_string(v_ok, E'\n')) END
        || CASE WHEN array_length(v_desc, 1) > 0
                THEN E'\n\n❓ *Não conheço* (saiu como você escreveu): ' || array_to_string(v_desc, '; ') ELSE '' END
        || CASE WHEN array_length(v_vazio, 1) > 0
                THEN E'\n\n⏸️ *Sem pedido, não imprimi:* ' || array_to_string(v_vazio, ', ') ELSE '' END
        || CASE WHEN v_qtd > 0 THEN E'\n\n_Errou alguma? Mande só a linha certa de novo (a comanda errada a cozinha descarta)._' ELSE '' END;
END;
$function$;
