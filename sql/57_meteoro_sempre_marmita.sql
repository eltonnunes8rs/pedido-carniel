-- 57 — Meteoro sempre gravado certo: qualquer grupo do dia com "meteoro" no tipo ou no nome
-- vira tipo MARMITA_METEORO e nome "Meteoro da Paixão" (vale para todos os caminhos:
-- agente de cardápio, cópia do dia anterior, oferta). Também corrige o grupo de hoje (id 608).

CREATE OR REPLACE FUNCTION trg_dia_config_meteoro_carniel() RETURNS trigger
LANGUAGE plpgsql AS $f$
BEGIN
  IF upper(translate(coalesce(NEW.tipo,'') || ' ' || coalesce(NEW.nome,''),
        'ÁÀÃÂÄÉÈÊËÍÌÎÏÓÒÕÔÖÚÙÛÜÇáàãâäéèêëíìîïóòõôöúùûüç',
        'AAAAAEEEEIIIIOOOOOUUUUCaaaaaeeeeiiiiooooouuuuc')) LIKE '%METEORO%'
     AND NEW.tipo IS DISTINCT FROM 'MARMITA_METEORO'
     AND NOT EXISTS (SELECT 1 FROM carniel_dia_config c
                     WHERE c.dia_id = NEW.dia_id AND c.tipo = 'MARMITA_METEORO'
                       AND c.id IS DISTINCT FROM NEW.id) THEN
    NEW.tipo := 'MARMITA_METEORO';
    NEW.nome := 'Meteoro da Paixão';
  END IF;
  RETURN NEW;
END;
$f$;

DROP TRIGGER IF EXISTS trg_dia_config_meteoro ON carniel_dia_config;
CREATE TRIGGER trg_dia_config_meteoro
  BEFORE INSERT OR UPDATE OF tipo, nome ON carniel_dia_config
  FOR EACH ROW EXECUTE FUNCTION trg_dia_config_meteoro_carniel();

-- corrige o de hoje (o gatilho ajusta tipo e nome)
UPDATE carniel_dia_config SET nome = nome, data_atualizacao = now()
WHERE id = 608 AND tipo = 'METEORO';
