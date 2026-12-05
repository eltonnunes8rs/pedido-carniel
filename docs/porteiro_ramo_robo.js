// APP ROBÔ — LÊ (04/12/2026): só olha a conversa "mensagens para mim" do número do restaurante.
// Guarda o que passa ali (para o app mostrar) e separa o comando que veio do app.
// Ramo paralelo: não muda nada nos nós antigos do Porteiro.
const b = $input.first().json.body || {};
const m = b.message || {};
if (b.EventType !== 'messages' || !m.chatid) return [];
const dig = (v) => String(v || '').split('@')[0].split(':')[0].replace(/\D/g, '');
const chat = String(m.chatid);
const dono = dig(b.owner);
if (!dono || chat.endsWith('@g.us') || dig(chat) !== dono) return [];
const t = String(m.messageType || '');
const tipo = t ? t.charAt(0).toLowerCase() + t.slice(1) : '';
if (['reactionMessage', 'protocolMessage', 'senderKeyDistributionMessage'].includes(tipo)) return [];
const c = (m.content && typeof m.content === 'object') ? m.content : {};
let texto = String(m.text || (typeof m.content === 'string' ? m.content : '') || c.text || c.contentText || c.body?.text || c.caption || '');
const MARCA = '⁣';
const doApp = m.wasSentByApi === true && texto.startsWith(MARCA);
texto = texto.split(MARCA).join('');
const ms = Number(m.messageTimestamp) || 0;
const seg = ms > 1e12 ? Math.floor(ms / 1000) : ms;
const tipoCmd = tipo === 'conversation' ? 'conversation' : 'extendedTextMessage';
const corpo = doApp ? {
  event: 'messages.upsert',
  instance: b.instanceName || '',
  server_url: b.BaseUrl || '',
  apikey: b.token || '',
  owner: b.owner || '',
  data: {
    key: { remoteJid: chat, fromMe: true, id: m.messageid || '', grupo: '', api: false },
    pushName: m.senderName || '',
    messageTimestamp: seg,
    messageType: tipoCmd,
    message: tipoCmd === 'conversation' ? { conversation: texto } : { extendedTextMessage: { text: texto } }
  }
} : null;
return [{ json: { msg_id: String(m.messageid || ''), de: (m.wasSentByApi === true && !doApp) ? 'ROBO' : 'VOCE', tipo, texto, seg, comando: doApp, corpo } }];
