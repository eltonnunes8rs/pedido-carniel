-- 56: cadastra o telefone da Erta Bampi (cadastro 186), que estava sem telefone.
-- Telefone confirmado pela conversa do WhatsApp (chat 554991612423) em 12/12/2026.
-- Só preenche se ainda estiver vazio e se nenhum outro cadastro usa esse número.
UPDATE carniel_clientes
   SET telefone_whatsapp = '554991612423'
 WHERE id = 186
   AND telefone_whatsapp IS NULL
   AND NOT EXISTS (SELECT 1 FROM carniel_clientes WHERE telefone_whatsapp = '554991612423')
RETURNING id, nome, telefone_whatsapp;
