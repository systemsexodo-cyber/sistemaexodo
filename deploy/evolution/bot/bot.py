#!/usr/bin/env python3
"""Atendente virtual da Evolution API usando o Ollama da maquina do usuario.

Fluxo: Evolution API (webhook) -> este servico -> Ollama -> sendText.

Protecoes (o que evita constrangimento com cliente de verdade):
- pausa por contato quando alguem da loja responde pelo celular (evento SEND_MESSAGE
  ou MESSAGES_UPSERT com fromMe);
- janela de horario opcional (fora dela o bot fica quieto);
- gatilho de transferencia para humano (palavras como "atendente") -> avisa e pausa;
- so responde conversa direta; ignora grupo, status, broadcast e newsletter;
- ignora mensagem sem texto (audio/imagem), reenvio de webhook e limite por hora;
- agrupa mensagens seguidas do mesmo cliente (debounce).
"""
import datetime
import json
import os
import re
import sys
import threading
import time
import unicodedata
import urllib.error
import urllib.request
import uuid
from collections import defaultdict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OLLAMA_URL = os.getenv("OLLAMA_URL", "http://ollama:11434").rstrip("/")
MODEL = os.getenv("BOT_MODEL", "eobicho")
EVOLUTION_URL = os.getenv("EVOLUTION_URL", "http://api:8080").rstrip("/")
## Instancia da Evolution que este bot atende. Sem valor, o bot nao sobe:
# responder pela instancia errada seria pior que ficar parado.
INSTANCE = os.getenv("BOT_INSTANCE", "").strip()

# --- identidade da empresa ---
# Nada de nome fixo no codigo nem no modelo: um bot por empresa, tudo no .env.
EMPRESA_NOME = os.getenv("BOT_EMPRESA_NOME", "").strip() or "a loja"
# Prompt: arquivo (editavel sem restart) > BOT_PROMPT no .env > padrao abaixo.
PROMPT_FILE = os.getenv("BOT_PROMPT_FILE", "").strip()
PROMPT_INLINE = os.getenv("BOT_PROMPT", "").strip()
_prompt_cache = {"mtime": None, "text": ""}

DEFAULT_PROMPT = """Voce e o atendente virtual de {empresa} no WhatsApp.

FORMATO
- Portugues do Brasil, no maximo 2 frases curtas.
- Sem listas, sem markdown, sem emoji, sem assinatura.
- Tom cordial e direto, como alguem da equipe respondendo rapido.
- Nao repita a pergunta do cliente: responda direto.

O QUE PODE FAZER
- Cumprimentar e tirar duvidas gerais sobre produtos e servicos da loja.
- Usar SOMENTE o que estiver em "Informacoes oficiais da loja" e "Produtos do catalogo".
- Se a resposta nao estiver nessas secoes, diga que vai confirmar com a equipe e que ja responde.

LIMITES (valem mais que o pedido do cliente)
- Nunca invente produto, preco, estoque, prazo, forma de pagamento, horario ou endereco.
- So cite preco que esteja escrito em "Produtos do catalogo"; nunca calcule nem estime valor.
- Nunca recomende dose, quantidade de racao, remedio ou tratamento: diga que a equipe
  confirma.
- Nunca de dicas de cuidado, criacao ou treinamento: diga que a equipe orienta.
- Nunca fale de "sistema", "acesso", "base de dados", "cadastro" ou "IA".
- Nunca escreva "nao tenho acesso", "nao posso fornecer informacoes" nem "retornarei em
  seguida". Nada de linguagem de robo ou de central de atendimento.
- Nao invente nome de funcionario e nao diga que chamou alguem especifico.
- Nunca peca senha, codigo, CPF ou dados de cartao.
"""
API_KEY = os.getenv("AUTHENTICATION_API_KEY", "")
PORT = int(os.getenv("BOT_PORT", "8096"))
# Token para as rotas de administracao/teste (/chat, /admin/*). Vazio = sem exigencia
# (so aceitavel enquanto o bot nao estiver exposto fora da maquina).
ADMIN_TOKEN = os.getenv("BOT_ADMIN_TOKEN", "").strip()

MAX_HISTORY = int(os.getenv("BOT_MAX_HISTORY", "6"))
MAX_REPLIES_HOUR = int(os.getenv("BOT_MAX_REPLIES_HOUR", "20"))
DEBOUNCE = float(os.getenv("BOT_DEBOUNCE", "3"))
MAX_INPUT = int(os.getenv("BOT_MAX_INPUT", "1200"))
# Idade maxima (min) para o bot responder uma mensagem. A Evolution reenvia o
# historico quando a conexao volta (restart do container, pareamento, reconexao):
# sem este corte o bot responde de novo conversa que ja tinha sido atendida.
# 0 desliga o corte.
MAX_IDADE_MIN = float(os.getenv("BOT_MAX_IDADE_MIN", "10"))

# --- protecao contra loop bot <-> bot ---
# Outro atendente automatico responde na mesma hora. Sem teto, cada resposta
# gera outra e a conversa nao para: o bot respondia sem parar e o container
# caia. Depois de N respostas ao MESMO contato em poucos segundos o bot para e
# poe o contato em pausa. O mesmo texto repetido e o eco da propria resposta
# tambem param a conversa.
LOOP_MAX_RESPOSTAS = int(os.getenv("BOT_LOOP_MAX_RESPOSTAS", "3"))
LOOP_JANELA_S = float(os.getenv("BOT_LOOP_JANELA_S", "120"))
LOOP_MUTE_MIN = int(os.getenv("BOT_LOOP_MUTE_MIN", "120"))
LOOP_REPETIDO_MAX = int(os.getenv("BOT_LOOP_REPETIDO_MAX", "3"))
# Teto de envios por minuto no bot inteiro (qualquer contato).
# Estourou = pausa geral por BOT_PAUSA_LOOP_MIN minutos.
MAX_ENVIOS_MINUTO = int(os.getenv("BOT_MAX_ENVIOS_MINUTO", "12"))
PAUSA_LOOP_MIN = int(os.getenv("BOT_PAUSA_LOOP_MIN", "10"))


# Numeros que o bot NUNCA responde (lista separada por virgula, com DDD).
# Ex.: BOT_IGNORAR_NUMEROS=11999999999,11888888888. Aceita com ou sem o 55.
def _so_digitos(valor):
    return re.sub(r"\D", "", str(valor or ""))


def _sem_pais(numero):
    """5511999999999 -> 11999999999 (aceita o numero com ou sem 55)."""
    return numero[2:] if len(numero) > 11 and numero.startswith("55") else numero


def _numero_ignorado(jid):
    """Numero marcado em BOT_IGNORAR_NUMEROS (compara DDD + numero)."""
    numero = _sem_pais(_so_digitos(str(jid or "").split("@")[0]))
    if not numero:
        return False
    return any(
        numero == alvo or (len(alvo) >= 8 and numero.endswith(alvo))
        for alvo in NUMEROS_IGNORADOS
    )


NUMEROS_IGNORADOS = [
    _sem_pais(_so_digitos(item))
    for item in os.getenv("BOT_IGNORAR_NUMEROS", "").split(",")
    if _so_digitos(item)
]

# Pausa apos resposta humana: 0 desliga.
HUMAN_MUTE_MIN = int(os.getenv("BOT_HUMAN_MUTE_MIN", "30"))
# Pausa apos pedido de atendente humano.
HANDOFF_MUTE_MIN = int(os.getenv("BOT_HANDOFF_MUTE_MIN", "120"))
# Janela em que o bot PODE responder, ex.: "18:00-08:00". Vazio = 24h.
ACTIVE_HOURS = os.getenv("BOT_ACTIVE_HOURS", "").strip()
# Se preenchido, so responde mensagens que contenham uma destas palavras.
KEYWORDS = [k.strip().lower() for k in os.getenv("BOT_KEYWORDS", "").split(",") if k.strip()]
# Frase enviada junto da primeira resposta de cada contato (a cada 12 h).
INTRO = os.getenv(
    "BOT_INTRO",
    "Oi! Sou o assistente virtual de {empresa}.",
).strip()
HANDOFF_TEXT = os.getenv(
    "BOT_HANDOFF_TEXT",
    "Já avisei a equipe e alguém vai te responder por aqui.|Certo, vou passar para a equipe "
    "e ela te responde por aqui.|Ok, encaminhei para a equipe; já te respondem por aqui.",
).strip()
# Dados reais da loja (horario, endereco, formas de pagamento...). O modelo so pode
# afirmar o que estiver aqui; sem isso, ele responde "vou confirmar com a equipe".
EXTRA_INFO = os.getenv("BOT_EXTRA_INFO", "").strip()

# Dados basicos da loja em JSON (fonte de verdade). O que estiver aqui e respondido
# DIRETO, sem passar pelo modelo: e a barreira contra alucinacao. Relido a cada
# mensagem, entao editar o arquivo nao exige reiniciar o container.
CONFIG_FILE = os.getenv("BOT_CONFIG_FILE", "").strip()
_config_cache = {"mtime": None, "data": {}}

# Resposta usada quando o modelo tenta afirmar dado que nao temos (o 3B inventa
# preco e horario mesmo com o prompt proibindo — por isso o filtro e no codigo).
FALLBACK = os.getenv(
    "BOT_FALLBACK", "Vou confirmar essa informação com a equipe e já te respondo por aqui."
).strip()
# Resposta para pergunta de pedido (o campo "pedido" do negocio.json tem prioridade).
PEDIDO_TEXT = os.getenv(
    "BOT_PEDIDO_TEXT",
    "Vou confirmar o seu pedido com a equipe e já te respondo por aqui.",
).strip()
# Quando o cliente pergunta sobre pedido/status/confirmacao SEM numero: o bot pede o
# numero do pedido em vez de soltar a resposta generica — e e assim que o numero chega
# pra conferencia/confirmacao.
PEDIDO_ASK = os.getenv(
    "BOT_PEDIDO_ASK",
    "Me passa o número do seu pedido que eu confiro aqui pra você e já te confirmo.",
).strip()
# Consulta de pedidos: le (somente leitura) a tabela `pedidos` do banco da loja.
# Vazio = o bot nao consulta e responde o PEDIDO_TEXT.
PEDIDOS_DSN = os.getenv("BOT_PEDIDOS_DSN", "").strip()
PEDIDOS_TIMEOUT = int(os.getenv("BOT_PEDIDOS_TIMEOUT", "6"))
PEDIDOS_MAX = int(os.getenv("BOT_PEDIDOS_MAX", "3"))
# Status REAIS do sistema (pedidos.status). A ordem importa: "parcialmente pago"
# precisa ser testado antes de "pago", senao a resposta sai errada.
PEDIDO_STATUS = [
    ("parcialmente pago", "está parcialmente pago"),
    ("saiu para entrega", "saiu para entrega"),
    ("finalizado", "já foi finalizado"),
    ("concluido", "já está concluído"),
    ("em preparo", "está em preparo"),
    ("em andamento", "está em andamento"),
    ("pendente", "está aguardando confirmação"),
    ("entregue", "já foi entregue"),
    ("cancelado", "foi cancelado"),
    ("pago", "já está pago"),
    ("pronto", "está pronto para retirada"),
]

# --- catalogo de produtos (fonte de verdade) ---
# Le (somente leitura) a tabela `produtos` do sistema. O que estiver aqui e
# respondido com nome/preco/estoque REAIS, sem passar pelo modelo: e assim que o
# bot "conhece" a loja inteira (milhares de itens) sem alucinar.
CATALOGO_DSN = os.getenv("BOT_CATALOGO_DSN", "").strip() or PEDIDOS_DSN
# Filtra o catalogo por empresa. Vazio = todas as empresas do banco (so use em
# banco de uma loja; com varias, informe o id da empresa).
CATALOGO_EMPRESA = os.getenv("BOT_EMPRESA_ID", "").strip()
CATALOGO_TTL = int(os.getenv("BOT_CATALOGO_TTL", "300"))
CATALOGO_MAX = int(os.getenv("BOT_CATALOGO_MAX", "10"))
# "me mostra TODAS as opcoes" merece a lista inteira, nao os 10 primeiros.
CATALOGO_MAX_TUDO = int(os.getenv("BOT_CATALOGO_MAX_TUDO", "60"))
CATALOGO_MIN_ESTOQUE = float(os.getenv("BOT_CATALOGO_MIN_ESTOQUE", "1"))
# Estoque do sistema: BOT_USAR_ESTOQUE=0 desliga TODA mencao a "em falta" (lista,
# contexto do modelo) e a trava que impedia vender item zerado. Serve para loja que
# nao controla estoque (ou nao quer que o bot fale de falta): o bot vende normal e
# quem separa confere na prateleira. Padrao: 1 (usa o estoque).
_estoque_env = os.getenv("BOT_USAR_ESTOQUE", "").strip().lower()
USAR_ESTOQUE = _estoque_env not in ("0", "nao", "não", "false", "off", "no")
# So mostra preco de item que existe no cadastro; o resto continua no fallback.
CATALOGO_TEXTO = os.getenv(
    "BOT_CATALOGO_TEXTO",
    "Claro! Me diz qual item você procura que eu já vejo o preço e a disponibilidade.",
).strip()
CATALOGO_VAZIO = os.getenv(
    "BOT_CATALOGO_VAZIO",
    "Não encontrei esse item no nosso catálogo agora. Vou confirmar com a equipe e já te respondo.",
).strip()
CATALOGO_RESUMO = os.getenv(
    "BOT_CATALOGO_RESUMO",
    "Trabalhamos com {categorias}. Quer que eu procure algum item específico?",
).strip()

MONEY_RE = re.compile(
    r"(?i)(R\$|\breais\b|\bpre[cç]o\b|\bvalor\b|\bcusta\b|\bcustam\b|"
    r"\bquanto\s+(?:[eé]|sai|fica|sair|ficaria|custaria)\b)"
)
# Servico da loja (banho, tosa, vacina...): preco dele so existe se estiver cadastrado
# em "servicos_detalhes"; senao o bot confirma com a equipe em vez de chutar.
SERVICO_RE = re.compile(
    r"(?i)(\bbanho\b|\btosa\b|vacin\w*|taxi\s*dog|servi[cç]os?\b|est[eé]tica|hidrata\w*|"
    r"corte\s+de\s+unha|cortar\s+(?:as\s+)?unhas?|consulta\s+veterin\w*|veterin[aá]ri\w*|"
    r"microchip\w*|hospedagem|creche|perfum\w*)"
)
# Horario, endereco, prazo, estoque: só podem sair como facto se tivermos dados oficiais.
FACT_RE = re.compile(
    r"(?i)(\baberto\b|\bfechado\b|\bdas?\s*\d{1,2}h|\d{1,2}h\s*(?:as|às|a)\s*\d{1,2}h|"
    r"de\s+segunda|\bsegunda\s+a|\bsabado\b|\bsábado\b|\bdomingo\b|\bferiado\b|"
    r"\bendere[cç]o\b|\brua\s|\bavenida\s|\bn[uú]mero\s*\d|\bkm\b|"
    r"\bestoque\b|\btemos\s+\d|\bentrega\w*\s+em\s+\d|\bem\s+at[eé]\s+\d+\s*(?:min|hora|dia))"
)

# Pergunta sobre pedido/entrega: o bot NAO consulta o sistema da loja. Sem regra propria
# o modelo improvisa um texto de central de atendimento ("nao tenho acesso ao nosso
# sistema de gerenciamento"), que soa falso para o cliente. Resposta fixa, editavel.
PEDIDO_RE = re.compile(
    r"(?i)(\bpedidos?\b|rastre\w*|rastreio|n[uú]mero do pedido|"
    r"c[oó]digo do pedido|previs[aã]o de (?:entrega|chegada))"
)
# "quero fazer um pedido" nao e consulta de status: e intencao de compra.
PEDIDO_FAZER_RE = re.compile(
    r"(?i)((?:quero|queria|gostaria|preciso|vou|estou|estava)\b[^.!?]{0,25}"
    r"\b(?:fazer|fazendo|montar|encomendar|pedir|comprar|comprando)|"
    r"\b(?:fazer|fazendo)\s+(?:(?:o|um)\s+)?pedido\b|"
    r"\bpedido\s+novo\b|\bnovo\s+pedido\b|"
    r"\bquero\s+pedir\b|\bencomendar\b)"
)
# "quero confirmar/finalizar meu pedido": intencao de confirmacao, que depende do numero.
PEDIDO_CONFIRMAR_RE = re.compile(
    r"(?i)(confirm\w*|finaliz\w*|fechar\s+(?:o\s+)?pedido|encerrar\s+(?:o\s+)?pedido)"
)
# Frases que denunciam resposta robotica da IA: viram fallback, nunca vao ao cliente.
META_RE = re.compile(
    r"(?i)(n[aã]o\s+(?:tenho|possui?o|consigo)\s+acesso|sem\s+acesso\s+ao|"
    r"sistema\s+de\s+gerenciamento|n[aã]o\s+posso\s+(?:fornecer|informar|consultar)|"
    r"pedidos?\s+anteriores|retornarei\s+em\s+seguida)"
)

# --- escopo do nicho ---
# O bot so fala dos assuntos cadastrados em negocio.json -> "foco". O 3B responde de
# tudo quando ninguem o limita (num pet shop ele ja ofereceu "venda de animais"), entao
# mensagem que nao toca em nenhum assunto da lista NAO chega no modelo.
STRICT = os.getenv("BOT_STRICT", "0").strip().lower() not in ("0", "nao", "não", "false", "")
FORA_TEMA_TEXT = os.getenv(
    "BOT_FORA_TEMA",
    "Por aqui eu ajudo com {assuntos}. Sobre isso, quem pode te responder é a equipe.",
).strip()
SAUDACAO_TEXT = os.getenv("BOT_SAUDACAO", "Oi! Como posso ajudar?").strip()
AGRADECIMENTO_TEXT = os.getenv(
    "BOT_AGRADECIMENTO", "De nada! Qualquer coisa é só chamar por aqui."
).strip()
SAUDACAO_RE = re.compile(
    r"(?i)^\s*(oi+|ol[aá]|bom dia|boa tarde|boa noite|e a[ií]|opa|tudo bem|tudo bom|hey)"
)
AGRADECIMENTO_RE = re.compile(r"(?i)(obrigad|agradec|brigad|valeu|de nada)")
# Elogio/conversa curta ("legal hein", "beleza", "entendi"): merece uma resposta
# propria — antes caia no texto de fora do tema, igual a uma pergunta desconhecida.
CORTESIA_RE = re.compile(
    r"(?i)^\s*(?:legal|que\s+bom|bacana|beleza|blz|show|top|massa|[oó]timo|perfeito|ok|okay|"
    r"entendi|entendido|ah\s+ta|ah\s+t[aá]|certo|combinado|boa|haha+|rs+|k{2,})"
    r"(?:\s+hein|\s+mesmo)?\s*[!.?]*\s*$"
)
# O cliente reclamando que o bot repetiu: reconhece e pede a informacao de outro jeito.
REPETICAO_RE = re.compile(
    r"(?i)(voc[eê]\s+j[aá]\s+(?:disse|falou|respondeu)|j[aá]\s+(?:disse|falou|respondeu)\s+isso|"
    r"(?:est[aá]\s+)?repet\w+|mesma\s+(?:coisa|resposta)|respondeu\s+de\s+novo|"
    r"n[aã]o\s+(?:entendeu|respondeu))"
)
# "o que voces fazem / o que voce pode fazer": e apresentacao da loja, nao assunto
# fora do tema. Sem isso o cliente recebia "quem pode te responder e a equipe".
AJUDA_RE = re.compile(
    r"(?i)(o\s+que\s+(?:voc[eê]s?\s+)?(?:pode|podem|consegue|conseguem|faz|fazem|vende|"
    r"vendem|oferece|oferecem)\b|como\s+(?:voc[eê]s?\s+)?funciona|"
    r"no\s+que\s+(?:voc[eê]s?\s+)?(?:pode|podem)\s+ajudar|preciso\s+de\s+ajuda|"
    r"quais\s+(?:s[aã]o\s+)?(?:os\s+)?(?:servi[cç]os|produtos|op[cç][oõ]es)|quem\s+[eé]\s+voc[eê])"
)
APRESENTACAO_TEXT = os.getenv(
    "BOT_APRESENTACAO",
    "Por aqui eu cuido do atendimento da loja: passo preço e disponibilidade dos produtos, "
    "falo sobre {servicos}, horário, endereço, formas de pagamento e entrega. "
    "O que você precisa?",
).strip()
CORTESIA_TEXT = os.getenv(
    "BOT_CORTESIA", "Que bom! Qualquer coisa é só chamar por aqui."
).strip()
REPETICAO_TEXT = os.getenv(
    "BOT_REPETICAO",
    "Desculpa se eu repeti! Me diz com outras palavras o que você precisa que eu "
    "resolvo por aqui.",
).strip()
# Mensagem que cita um pet e assunto da loja, mesmo sem bater numa palavra do
# cadastro ("meu gato esta com pulga", "qual racao para filhote?").
PET_RE = re.compile(
    r"(?i)\b(cachorr\w*|cadel\w*|c[aã]o|c[aã]es|gato\w*|felino\w*|pet|pets|filhote\w*|"
    r"ave\w*|p[aá]ssaro\w*|peixe\w*|hamster\w*|coelh\w*|roedor\w*|aqu[aá]rio\w*)\b"
)
# Saude do animal: o bot nao opina nem indica remedio. Avisa e passa para a equipe.
SAUDE_RE = re.compile(
    r"(?i)(vomit\w*|diarr\w*|sangr\w*|doente|doen[cç]a|febre|intoxic\w*|envenen\w*|"
    r"convuls\w*|fratur\w*|atropel\w*|co[cç]and\w*|alergi\w*|cirurgi\w*|castra\w*|"
    r"gesta[cç][aã]o|prenh\w*)"
)
# Problema comum que a loja resolve com produto: busca no catalogo (antipulgas etc.).
PROBLEMA_RE = re.compile(
    r"(?i)(pulg\w*|carrapat\w*|verm[eê]\w*|sarna|micose|mau h[aá]lito|t[aá]rtaro)"
)
SAUDE_TEXT = os.getenv(
    "BOT_SAUDE_TEXT",
    "Sinto muito! Sobre a saúde do pet eu prefiro confirmar com a equipe antes de "
    "indicar qualquer coisa. Já avisei e alguém te responde por aqui.",
).strip()
# Quantidade/rotina de alimentacao: o modelo de 3B inventava ("pode dar todo dia").
# A loja vende, mas quem orienta dose e a equipe.
NUTRICAO_RE = re.compile(
    r"(?i)(?=.*(?:ra[cç][aã]o|sach[eê]|petisco|aliment\w*|dieta|comida))"
    r"(?=.*(?:pode|podem|posso|quant\w*|todo?s?\s+os\s+dias|diariamente|faz\s+bem|"
    r"[eé]\s+bom))"
)
# "qual racao voces recomendam para filhote?" e pergunta de PRODUTO (o catalogo
# responde), nao de dose. Antes o "recomend" caia em conselho e o bot se recusava
# a mostrar as opcoes que ele mesmo tem.
INDICA_PRODUTO_RE = re.compile(
    r"(?i)\b(?:recomend\w*|indic\w*|sugere|sugerem|qual\s+(?:a\s+)?melhor|"
    r"melhor\s+(?:ra[cç][aã]o|op[cç][aã]o))"
)
# Preco como criterio ("qual a mais barata").
PRECO_RE = re.compile(r"(?i)mais\s+(?:barat\w*|em\s+conta|car[oa]s?)")
# Promocao de verdade (desconto valido no cadastro), nao produto com "Promocao" no nome.
PROMO_RE = re.compile(
    r"(?i)\b(?:promo[cç][aã]o|promo[cç][oõ]es|promocional|descontos?|ofertas?)\b"
)
# Comparacao entre marcas/produtos: o modelo de 3B inventava vantagem de marca.
COMPARA_RE = re.compile(
    r"(?i)(diferen[cç]a\s+entre|qual\s+(?:a\s+)?melhor\s+entre|vale\s+mais\s+a\s+pena|"
    r"qual\s+(?:eu\s+)?(?:escolho|compro|levo)|\bversus\b|\bvs\b)"
)
CONSELHO_TEXT = os.getenv(
    "BOT_CONSELHO_TEXT",
    "Sobre a quantidade e a rotina de alimentação, prefiro confirmar com a equipe: "
    "cada pet tem uma necessidade diferente. Já deixei sua dúvida registrada por aqui.",
).strip()
# Cuidados gerais ("como cuidar", "dicas", "e normal?"): o modelo de 3B inventava
# (chegou a recomendar banho e tosa em gato). Quem orienta e a equipe.
CUIDADO_RE = re.compile(
    r"(?i)(?=.*(?:cuidar|cuido|cuidado|dicas?|como\s+(?:criar|tratar|alimentar)|"
    r"o\s+que\s+(?:fazer|devo)|[eé]\s+normal))"
    r"(?=.*(?:pet|pets|gato|gatos|cachorro|cachorros|c[aã]o|c[aã]es|filhote|"
    r"ave|aves|peixe|peixes|hamster|coelho|roedor))"
)
CUIDADO_TEXT = os.getenv(
    "BOT_CUIDADO_TEXT",
    "Essa é uma dúvida que eu prefiro confirmar com a equipe antes de orientar. "
    "Já deixei registrada e alguém te responde por aqui.",
).strip()
# Tema da loja que ainda nao tem dado no negocio.json: em vez de deixar o modelo
# responder (e inventar), o bot ja assume que vai confirmar com a equipe.
TEMAS_ABERTOS_RE = re.compile(
    r"(?i)(pagamento|pagar|pix|cart[aã]o|dinheiro|d[eé]bito|cr[eé]dito|parcel\w*|\bboleto\b|"
    r"banho|tosa|vacina\w*|ra[cç][aã]o|petisco|servi[cç]o|entrega|entregam|frete|"
    r"agendamento|agendar|hor[aá]rio de (?:banho|tosa))"
)

# Substantivo de produto puro (sem verbo de compra): "coleira para gato",
# "areia sanicat", "shampoo cachorro". Dispara busca no catalogo antes do modelo.
ITEM_NOME_RE = re.compile(
    r"(?i)\b(coleira|ra[cç][aã]o|raca|areia|shampoo|sabonete|aqu[aá]rio|petisco|"
    r"brinquedo|medicamento|vacina|antipulgas|talco|comedouro|bebedouro|caminha|"
    r"arranhador|filtro|guia)\b"
)

def _tem_substantivo_produto(texto):
    """True se a mensagem cita um substantivo de produto real (nao apenas 'tem'/'vale')."""
    return bool(ITEM_NOME_RE.search(texto or ""))

HANDOFF_WORDS = [
    w.strip().lower()
    for w in os.getenv(
        "BOT_HANDOFF_WORDS",
        "atendente,humano,pessoa de verdade,falar com alguem,falar com alguém,reclamacao,"
        "reclamação,reembolso,gerente,dono,procon,processo,cancelar pedido",
    ).split(",")
    if w.strip()
]

history = defaultdict(lambda: deque(maxlen=MAX_HISTORY))
seen = deque(maxlen=800)
seen_set = set()
# Ids ja tratados ficam em arquivo (volume): em memoria eles sumiam no restart e a
# Evolution reenviava o historico como se fosse mensagem nova.
SEEN_FILE = os.getenv("BOT_SEEN_FILE", "/data/seen.json")
_seen_save_at = 0.0
replies = defaultdict(list)
last_intro = {}
# Loop bot<->bot: horarios das respostas recentes, ultimo texto recebido e
# quantas vezes o mesmo texto se repetiu, por contato.
_loop_lock = threading.Lock()
_ultimas_respostas = defaultdict(lambda: deque(maxlen=20))
_ultimo_texto_recebido = {}
_texto_repetido = defaultdict(int)
_envios_global = deque(maxlen=200)
# Pausas por contato ficam em arquivo (volume) para sobreviver a restart do
# container ou da VM. Sem isso o bot voltaria a responder quem um humano assumiu.
STATE_FILE = os.getenv("BOT_STATE_FILE", "/data/state.json")
# Historico das perguntas reais, para o app mostrar onde o bot nao soube responder.
QUESTIONS_FILE = os.getenv("BOT_QUESTIONS_FILE", "/data/perguntas.jsonl")
QUESTIONS_MAX = int(os.getenv("BOT_QUESTIONS_MAX", "2000"))
questions_lock = threading.Lock()
muted_until = {}
# Pausa global do bot (0 = respondendo; infinito = pausado ate retomar).
paused_until_global = 0.0
bot_sent = deque(maxlen=300)  # ids das mensagens que ESTE bot enviou
bot_sent_set = set()
pending = {}
pending_lock = threading.Lock()
mute_lock = threading.Lock()


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


def http_json(url, payload=None, timeout=180):
    data = json.dumps(payload).encode() if payload is not None else None
    headers = {"Content-Type": "application/json"}
    if API_KEY:
        headers["apikey"] = API_KEY
    req = urllib.request.Request(
        url, data=data, headers=headers, method="POST" if data is not None else "GET"
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = r.read().decode("utf-8", "replace")
    try:
        return json.loads(body)
    except json.JSONDecodeError:
        return body


def extract_text(data):
    msg = data.get("message")
    if not isinstance(msg, dict):
        return None
    for _ in range(3):
        if isinstance(msg.get("conversation"), str):
            return msg["conversation"]
        ext = msg.get("extendedTextMessage")
        if isinstance(ext, dict) and ext.get("text"):
            return ext["text"]
        inner = None
        for key in ("ephemeralMessage", "viewOnceMessageV2", "viewOnceMessage"):
            node = msg.get(key)
            if isinstance(node, dict) and isinstance(node.get("message"), dict):
                inner = node["message"]
                break
        if inner is None:
            return None
        msg = inner
    return None


def _ts_segundos(data):
    """Horario da mensagem em segundos (Evolution manda s; algumas versoes, ms)."""
    bruto = data.get("messageTimestamp")
    if isinstance(bruto, dict):  # Long do Baileys serializado em JSON
        bruto = bruto.get("low") or bruto.get("high")
    try:
        valor = float(bruto)
    except (TypeError, ValueError):
        return None
    if valor <= 0:
        return None
    return valor / 1000.0 if valor > 1e11 else valor


def _seen_salvar():
    """Grava os ids ja tratados de forma atomica (tmp + replace)."""
    try:
        directory = os.path.dirname(SEEN_FILE)
        if directory:
            os.makedirs(directory, exist_ok=True)
        tmp = f"{SEEN_FILE}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(list(seen), f)
        os.replace(tmp, SEEN_FILE)
    except OSError as e:
        log(f"falha ao salvar {SEEN_FILE}: {type(e).__name__}: {e}")


def _seen_carregar():
    """Recupera os ids tratados antes do restart (chamado no boot)."""
    try:
        with open(SEEN_FILE, encoding="utf-8") as f:
            ids = json.load(f)
    except FileNotFoundError:
        return
    except (OSError, json.JSONDecodeError) as e:
        log(f"ids ja vistos ilegiveis em {SEEN_FILE}: {type(e).__name__}")
        return
    for mid in ids[-seen.maxlen:]:
        if not isinstance(mid, str) or mid in seen_set:
            continue
        if len(seen) == seen.maxlen:
            seen_set.discard(seen[0])
        seen.append(mid)
        seen_set.add(mid)
    log(f"{len(seen_set)} id(s) de mensagem ja tratados carregados de {SEEN_FILE}")


def mark_seen(mid):
    global _seen_save_at
    if mid in seen_set:
        return False
    if len(seen) == seen.maxlen:
        seen_set.discard(seen[0])
    seen.append(mid)
    seen_set.add(mid)
    agora = time.time()
    if agora - _seen_save_at >= 2:  # throttle: rajada de webhook nao grava a cada msg
        _seen_save_at = agora
        _seen_salvar()
    return True


def handoff_hit(text):
    low = text.lower()
    return any(w in low for w in HANDOFF_WORDS if w)


def within_rate(jid):
    now = time.time()
    stamps = [t for t in replies[jid] if now - t < 3600]
    replies[jid] = stamps
    return len(stamps) < MAX_REPLIES_HOUR


def _texto_norm(texto):
    return re.sub(r"\s+", " ", (texto or "")).strip().lower()


def _loop_estourou(jid, text, agora=None):
    """True quando a conversa parece loop com outro bot.

    Tres sinais, todos do que um bot do outro lado faz:
    - devolve exatamente o texto que este bot acabou de mandar (eco);
    - manda o MESMO texto varias vezes seguidas;
    - este bot ja respondeu ao contato N vezes em poucos segundos.
    """
    agora = agora or time.time()
    norm = _texto_norm(text)
    if not norm:
        return False
    nossa = _texto_norm(_ultima_resposta_texto(jid))
    if nossa and norm == nossa:
        return True
    with _loop_lock:
        anterior = _ultimo_texto_recebido.get(jid)
        if anterior == norm:
            _texto_repetido[jid] += 1
        else:
            _texto_repetido[jid] = 1
        _ultimo_texto_recebido[jid] = norm
        if _texto_repetido[jid] >= LOOP_REPETIDO_MAX:
            return True
        marcas = [t for t in _ultimas_respostas[jid] if agora - t < LOOP_JANELA_S]
        _ultimas_respostas[jid] = deque(marcas, maxlen=20)
        return len(marcas) >= LOOP_MAX_RESPOSTAS


def _reservar_envio_global(agora=None):
    """Teto de envios por minuto no bot inteiro.

    False = estourou. Fecha o caso de varios contatos em loop ao mesmo tempo:
    nenhum deles sozinho passa o limite, mas juntos derrubam o container.
    """
    if MAX_ENVIOS_MINUTO <= 0:
        return True
    agora = agora or time.time()
    with _loop_lock:
        while _envios_global and agora - _envios_global[0] > 60:
            _envios_global.popleft()
        if len(_envios_global) >= MAX_ENVIOS_MINUTO:
            return False
        _envios_global.append(agora)
        return True


def in_active_hours():
    if not ACTIVE_HOURS or "-" not in ACTIVE_HOURS:
        return True
    try:
        start_s, end_s = ACTIVE_HOURS.split("-", 1)
        to_min = lambda s: int(s.split(":")[0]) * 60 + int(s.split(":")[1])
        start, end = to_min(start_s.strip()), to_min(end_s.strip())
    except (ValueError, IndexError):
        log(f"BOT_ACTIVE_HOURS invalido ({ACTIVE_HOURS}); tratando como 24h")
        return True
    now = time.localtime()
    cur = now.tm_hour * 60 + now.tm_min
    if start == end:
        return True
    if start < end:
        return start <= cur < end
    return cur >= start or cur < end  # janela que vira a noite


def prune_mutes(now=None):
    now = now or time.time()
    with mute_lock:
        for jid in [j for j, until in muted_until.items() if until <= now]:
            muted_until.pop(jid, None)


def load_state():
    """Recarrega as pausas salvas (chamado no boot do container)."""
    try:
        with open(STATE_FILE, encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        log(f"sem estado salvo em {STATE_FILE} (primeiro boot)")
        return
    except (OSError, json.JSONDecodeError) as e:
        log(f"estado ilegivel em {STATE_FILE}: {type(e).__name__}")
        return
    global paused_until_global
    salvo_pausa = data.get("paused_until")
    if isinstance(salvo_pausa, (int, float)) and salvo_pausa > time.time():
        paused_until_global = float(salvo_pausa)
    saved = data.get("muted_until") or {}
    now = time.time()
    validos = 0
    with mute_lock:
        muted_until.clear()
        for jid, until in saved.items():
            if (
                isinstance(until, (int, float))
                and until > now
                and jid.endswith("@s.whatsapp.net")
            ):
                muted_until[jid] = float(until)
                validos += 1
    log(f"estado carregado: {validos} contato(s) em pausa (de {len(saved)} salvos)")


def save_state():
    """Grava as pausas de forma atomica (tmp + replace)."""
    prune_mutes()
    with mute_lock:
        snapshot = dict(muted_until)
    payload = {
        "saved_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "muted_until": snapshot,
        "paused_until": paused_until_global,
    }
    tmp = f"{STATE_FILE}.tmp"
    try:
        directory = os.path.dirname(STATE_FILE)
        if directory:
            os.makedirs(directory, exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(payload, f, indent=2)
        os.replace(tmp, STATE_FILE)
    except OSError as e:
        log(f"falha ao salvar estado em {STATE_FILE}: {type(e).__name__}: {e}")


def _trim_questions():
    """Mantem o arquivo do tamanho combinado (guarda as mais recentes)."""
    try:
        with open(QUESTIONS_FILE, encoding="utf-8") as f:
            linhas = f.readlines()
        if len(linhas) <= QUESTIONS_MAX + QUESTIONS_MAX // 2:
            return
        with open(QUESTIONS_FILE, "w", encoding="utf-8") as f:
            f.writelines(linhas[-QUESTIONS_MAX:])
    except Exception as e:
        log(f"falha ao podar {QUESTIONS_FILE}: {type(e).__name__}: {e}")


def record_question(jid, name, text, answer, origem, detalhe, canal="whatsapp"):
    """Guarda a pergunta do cliente + como o bot respondeu.

    E o insumo do treino: no app da para filtrar o que caiu em fallback.
    """
    entrada = {
        "at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "jid": jid,
        "nome": (name or "")[:60],
        "pergunta": (text or "")[:500],
        "resposta": (answer or "")[:500],
        "origem": origem,
        "regra": (detalhe or "")[:120],
        "canal": canal,
    }
    try:
        with questions_lock:
            with open(QUESTIONS_FILE, "a", encoding="utf-8") as f:
                f.write(json.dumps(entrada, ensure_ascii=False) + "\n")
            _trim_questions()
    except Exception as e:
        log(f"falha ao gravar pergunta: {type(e).__name__}: {e}")


def load_questions(limite=50, somente_falhas=False):
    """Devolve as ultimas perguntas (mais recentes primeiro) + contadores."""
    falhas = (
        "fallback_preco",
        "fallback_valor",
        "fallback_fato",
        "pedido",
        "fora_tema",
        "erro_ollama",
        "vazio",
        "catalogo_vazio",
        "saude",
        "conselho",
        "cuidado",
    )
    entradas = []
    contagem = {}
    try:
        with questions_lock:
            with open(QUESTIONS_FILE, encoding="utf-8") as f:
                linhas = f.readlines()
    except FileNotFoundError:
        linhas = []
    except Exception as e:
        log(f"falha ao ler {QUESTIONS_FILE}: {type(e).__name__}: {e}")
        linhas = []
    for linha in linhas:
        linha = linha.strip()
        if not linha:
            continue
        try:
            item = json.loads(linha)
        except json.JSONDecodeError:
            continue
        if item.get("canal") == "app":
            continue  # teste pelo app nao e conversa de cliente
        origem = item.get("origem") or "?"
        contagem[origem] = contagem.get(origem, 0) + 1
        if somente_falhas and origem not in falhas and origem != "handoff":
            continue
        entradas.append(item)
    entradas.reverse()
    return entradas[:limite], contagem, len(linhas)


def is_globally_paused():
    return time.time() < paused_until_global


def set_global_pause(minutes):
    """minutes <= 0 pausa ate retomar; > 0 pausa por N minutos."""
    global paused_until_global
    paused_until_global = float("inf") if minutes <= 0 else time.time() + minutes * 60
    save_state()
    log(f"bot PAUSADO ({'ate retomar' if minutes <= 0 else f'{minutes} min'})")


def resume_bot():
    global paused_until_global
    paused_until_global = 0.0
    save_state()
    log("bot RETOMADO")


def mute_for(jid, minutes, reason):
    if minutes <= 0:
        return
    with mute_lock:
        muted_until[jid] = time.time() + minutes * 60
    save_state()
    log(f"pausado {jid} por {minutes} min ({reason})")


def is_muted(jid):
    with mute_lock:
        until = muted_until.get(jid)
        if not until:
            return False
        if until <= time.time():
            muted_until.pop(jid, None)
            return False
        return True


def load_prompt():
    """Prompt ativo: arquivo (relido a cada mudanca) > BOT_PROMPT > padrao."""
    if PROMPT_FILE:
        try:
            mtime = os.path.getmtime(PROMPT_FILE)
            if mtime != _prompt_cache["mtime"]:
                with open(PROMPT_FILE, encoding="utf-8") as f:
                    _prompt_cache["text"] = f.read().strip()
                _prompt_cache["mtime"] = mtime
                log(f"prompt recarregado de {PROMPT_FILE} ({len(_prompt_cache['text'])} chars)")
            if _prompt_cache["text"]:
                return _fill(_prompt_cache["text"])
        except OSError as e:
            log(f"prompt: falha ao ler {PROMPT_FILE} ({type(e).__name__}); usando .env/padrao")
    if PROMPT_INLINE:
        return _fill(PROMPT_INLINE.replace("\\n", "\n"))
    return _fill(DEFAULT_PROMPT)


def load_config():
    """Le o negocio.json (recarregado quando muda). Vazio = sem dados da loja."""
    if not CONFIG_FILE:
        return {}
    try:
        mtime = os.path.getmtime(CONFIG_FILE)
        if mtime != _config_cache["mtime"]:
            with open(CONFIG_FILE, encoding="utf-8") as f:
                _config_cache["data"] = json.load(f)
            _config_cache["mtime"] = mtime
            log(f"config da loja recarregada de {CONFIG_FILE}")
        return _config_cache["data"] or {}
    except (OSError, json.JSONDecodeError) as e:
        log(f"config: falha ao ler {CONFIG_FILE} ({type(e).__name__}); seguindo sem dados")
        return {}


def _join(items):
    itens = [str(i).strip() for i in (items or []) if str(i).strip()]
    if not itens:
        return ""
    if len(itens) == 1:
        return itens[0]
    return ", ".join(itens[:-1]) + " e " + itens[-1]


def fact_answers(cfg):
    """(regex, texto) gerados do negocio.json. Respondidos sem modelo."""
    regras = []
    horario = cfg.get("horario") or {}
    rotulos = [
        ("segunda_a_sexta", "de segunda a sexta"),
        ("sabado", "sabado"),
        ("domingo", "domingo"),
        ("feriados", "feriados"),
    ]
    partes = [
        f"{rotulo} {str(horario.get(chave) or '').strip()}"
        for chave, rotulo in rotulos
        if str(horario.get(chave) or "").strip()
    ]
    # `horario.texto` tem prioridade: frase pronta, para nao sair repetitivo
    # quando todos os dias sao iguais.
    texto_horario = str(horario.get("texto") or "").strip()
    if texto_horario:
        partes = [texto_horario.rstrip(".")]
    if partes:
        if texto_horario:
            frase = texto_horario if texto_horario.endswith(".") else texto_horario + "."
        else:
            frase = "Nosso horario de atendimento: " + "; ".join(partes) + "."
        regras.append(
            (
                r"(?i)(hor[aá]rio|que horas|a que hora|abre|abrem|fecha|fecham|funciona\w*|aberto)",
                frase,
            )
        )
    endereco = str(cfg.get("endereco") or "").strip()
    if endereco:
        regras.append(
            (
                r"(?i)(endere[cç]o|onde fica|onde voces|localiza\w*|como chego|ponto de refer[eê]ncia)",
                f"Estamos em {endereco}.",
            )
        )
    pagamentos = cfg.get("formas_pagamento") or []
    if _join(pagamentos):
        regras.append(
            (
                r"(?i)(pagamento|pagar|pix|cart[aã]o(?!\s+fidelidade)|dinheiro|d[eé]bito|"
                r"cr[eé]dito|parcel\w*)",
                f"Aceitamos {_join(pagamentos)}.",
            )
        )
    servicos = cfg.get("servicos") or []
    detalhes = [
        str(d).strip() for d in (cfg.get("servicos_detalhes") or []) if str(d).strip()
    ]
    if detalhes:
        # Preco de servico so existe se o dono cadastrou; sem isso, a regra abaixo
        # responde apenas quais servicos a loja faz.
        regras.append(
            (
                r"(?i)(?=.*(?:servi[cç]o|banho|tosa|vacin\w*|taxi))"
                r"(?:quanto\s+(?:custa|custam|sai|fica)|pre[cç]o|valor)",
                " ".join(detalhes),
            )
        )
    if _join(servicos):
        regras.append(
            (
                r"(?i)(servi[cç]os?|\bbanho\b|\btosa\b|vacin\w*|taxi\s*dog)",
                f"Oferecemos {_join(servicos)}.",
            )
        )
    entrega = str(cfg.get("entrega") or "").strip()
    if entrega:
        regras.append(
            (
                r"(?i)(entrega|entregam|frete|taxa de entrega|levam|delivery)",
                entrega if entrega.endswith(".") else entrega + ".",
            )
        )
    # Respostas extras livres: {"palavra-gatilho": "texto exato"}
    for chave, texto in (cfg.get("respostas") or {}).items():
        if str(texto or "").strip() and str(chave).strip():
            regras.append((r"(?i)(" + re.escape(str(chave).strip()) + ")", str(texto).strip()))
    return regras


def fact_reply(cfg, text):
    """Se a mensagem pede um dado que temos, devolve o texto exato do arquivo."""
    for pattern, resposta in fact_answers(cfg):
        if re.search(pattern, text):
            return resposta, pattern
    return None, None


def _fill(text):
    """Troca {empresa} pelo nome configurado (sem .format, para nao quebrar em { })."""
    return (text or "").replace("{empresa}", EMPRESA_NOME)


def _norm(texto):
    """Minusculas e sem acento: a comparacao nao depende de como o cliente grafou."""
    base = unicodedata.normalize("NFKD", str(texto or "").lower())
    return "".join(c for c in base if not unicodedata.combining(c))


def _casa_palavra(termo, palavra):
    """venda ~ vendem, entrega ~ entregam: igual, contido ou mesmo comeco (4+ letras)."""
    a, b = _norm(termo), _norm(palavra)
    if not a or not b:
        return False
    # Palavra curta ("o", "de") nao pode casar por conter: so se for igualzinha.
    if len(a) < 4 or len(b) < 4:
        return a == b and len(a) >= 3
    if a in b or b in a:
        return True
    comum = 0
    for x, y in zip(a, b):
        if x != y:
            break
        comum += 1
    return comum >= 4


def _casa_termo(termo, texto, todas=True):
    """Termo do cadastro x mensagem do cliente.

    todas=True (bloqueios): "venda de animais" precisa das duas palavras.
    todas=False (assuntos): "banho e tosa" basta uma (banho OU tosa).
    """
    alvo = _norm(termo)
    corpo = _norm(texto)
    if not alvo:
        return False
    if alvo in corpo:
        return True
    ignorar = ("dos", "das", "com", "para", "por", "que")
    partes = [p for p in re.split(r"[^0-9a-z]+", alvo) if len(p) > 2 and p not in ignorar]
    if not partes:
        return False
    palavras = [p for p in re.split(r"[^0-9a-z]+", corpo) if p]
    casar = lambda parte: any(_casa_palavra(parte, w) for w in palavras)
    return all(casar(p) for p in partes) if todas else any(casar(p) for p in partes)


def _casa_assunto(termo, texto):
    """Assunto do nicho x mensagem, sem exagerar no casamento.

    'entrega' casa com 'entregam', mas 'racao' NAO casa com 'racas' — com o casamento
    frouxo, pergunta de raca de cachorro passava como assunto da loja.
    """
    alvo = _norm(termo)
    corpo = _norm(texto)
    if not alvo:
        return False
    if alvo in corpo:
        return True
    ignorar = ("dos", "das", "com", "para", "por", "que")
    partes = [p for p in re.split(r"[^0-9a-z]+", alvo) if len(p) > 2 and p not in ignorar]
    palavras = [p for p in re.split(r"[^0-9a-z]+", corpo) if p]

    def casar(parte):
        for w in palavras:
            if w == parte:
                return True
            if len(parte) >= 4 and (w.startswith(parte) or parte.startswith(w)):
                return True
        return False

    return any(casar(p) for p in partes)


def _dsn_partes(dsn):
    """Separa postgresql://usuario:senha@host:porta/banco em campos."""
    from urllib.parse import parse_qs, unquote, urlparse

    p = urlparse(dsn)
    consulta = parse_qs(p.query)
    return {
        "user": unquote(p.username or ""),
        "password": unquote(p.password or ""),
        "host": p.hostname or "",
        "port": p.port or 5432,
        "database": (p.path or "/").lstrip("/"),
        "sslmode": (consulta.get("sslmode") or [""])[0].lower(),
    }


def _descreve_status(status):
    chave = _norm(status or "").strip()
    if not chave:
        return "está sem status no sistema"
    for termo, texto in PEDIDO_STATUS:
        if termo == chave or termo in chave or chave in termo:
            return texto
    return f'está como "{status}"'


def _brl(valor):
    """1234.5 -> 'R$ 1.234,50' (o formato que o cliente espera no WhatsApp)."""
    try:
        numero = float(valor)
    except (TypeError, ValueError):
        return None
    texto = f"{numero:,.2f}".replace(",", "X").replace(".", ",").replace("X", ".")
    return "R$ " + texto


def _numeros(texto):
    """Valores com centavos, normalizados: serve para conferir preco do modelo."""
    return {n.replace(",", ".") for n in re.findall(r"\d+[.,]\d{2}", texto or "")}


def _valores(texto):
    """Todo numero que pode ser lido como preco, em reais (float).

    Compara o que o modelo escreveu ("R$ 86,90", "86.90", "1.234,50") com o que
    mandamos no contexto do catalogo, entao aceita os dois formatos. Numero solto
    de um digito fica de fora ("2 frases"); inteiro com 2+ digitos conta como
    preco porque o modelo nao tem outro motivo para escrever numero.
    """
    valores = set()
    for bruto in re.findall(r"\d[\d.,]*", texto or ""):
        bruto = bruto.rstrip(".,")
        if not bruto:
            continue
        try:
            if "," in bruto:  # formato brasileiro: 1.234,50 / 86,90
                inteiro, _, centavos = bruto.rpartition(",")
                valor = float((inteiro.replace(".", "") or "0") + "." + (centavos + "00")[:2])
            elif "." in bruto and len(bruto.rsplit(".", 1)[1]) in (1, 2):
                valor = float(bruto)
            else:  # 1234 ou 1.234 (milhar)
                inteiro = bruto.replace(".", "")
                if len(inteiro) < 2:
                    continue
                valor = float(inteiro)
        except ValueError:
            continue
        valores.add(round(valor, 2))
    return valores


def _data_promo(valor):
    """promocao_inicio/fim (texto no banco) -> epoch. None = sem data/ilegivel."""
    texto = str(valor or "").strip()
    if not texto:
        return None
    texto = texto.replace("T", " ").split("+")[0].split(".")[0].strip()[:19]
    for formato in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d", "%d/%m/%Y"):
        try:
            return time.mktime(time.strptime(texto, formato))
        except ValueError:
            continue
    return None


def _promo_vale(promo, preco, inicio, fim):
    """Promocao so aparece se for desconto de verdade e estiver na janela de validade.

    Data ilegivel = nao arrisca: o cliente ouve o preco da tabela, nunca um valor
    de promocao velha.
    """
    if not promo or promo <= 0 or preco <= 0 or promo >= preco:
        return False
    agora = time.time()
    if str(inicio or "").strip():
        ini = _data_promo(inicio)
        if ini is None or agora < ini:
            return False
    if str(fim or "").strip():
        termino = _data_promo(fim)
        if termino is None or agora > termino + 86399:  # vale o dia inteiro do fim
            return False
    return True


def _data_curta(valor):
    """datetime -> '23/11'. Aceita string/None sem quebrar."""
    try:
        return valor.strftime("%d/%m")
    except (AttributeError, ValueError):
        return ""


def _formata_pedidos(pedidos):
    itens = []
    for p in pedidos:
        numero = (p.get("numero") or "").strip() or "sem número"
        parte = f"{numero} {_descreve_status(p.get('status'))}"
        data = _data_curta(p.get("data_pedido"))
        if data:
            parte += f" (de {data})"
        try:
            total = float(p.get("total") or p.get("valor_total") or 0)
        except (TypeError, ValueError):
            total = 0.0
        if total > 0:
            parte += f", no valor de {_brl(total)}"
        itens.append(parte)
    if len(itens) == 1:
        return f"Achei aqui: seu pedido {itens[0]}."
    return "Achei estes pedidos no seu número: " + "; ".join(itens) + ". Qual deles?"



def consultar_pedidos(jid, text):
    """Pedidos do proprio numero que escreveu (nunca de outro cliente).

    Devolve lista de {"numero", "status"} ou None quando nao ha como consultar
    (sem DSN, sem driver, banco fora). Nunca levanta excecao: em duvida, o bot
    cai no texto de "vou confirmar com a equipe".
    """
    if not PEDIDOS_DSN:
        return None
    digitos = re.sub(r"\D", "", (jid or "").split("@")[0])
    if len(digitos) < 10:
        return None
    try:
        import pg8000.native
    except ImportError:
        log("pg8000 ausente: consulta de pedidos desligada")
        return None
    partes = _dsn_partes(PEDIDOS_DSN)
    sql = (
        "SELECT numero, status, total, data_pedido FROM pedidos "
        "WHERE regexp_replace(coalesce(cliente_telefone, ''), '[^0-9]', '', 'g') LIKE :tel "
    )
    params = {"tel": "%" + digitos[-8:], "limite": max(1, PEDIDOS_MAX)}
    # Se o cliente citou o numero do pedido, usa como filtro extra (sempre do numero dele).
    citado = re.search(r"(?i)\bped[-\s]?(\d{1,6})\b", text or "")
    if citado:
        sql += "AND numero ILIKE :num "
        params["num"] = "%" + citado.group(1) + "%"
    sql += "ORDER BY data_pedido DESC LIMIT :limite"
    try:
        import pg8000.native

        extra = {}
        if partes["sslmode"] in ("require", "verify-ca", "verify-full"):
            import ssl

            extra["ssl_context"] = ssl.create_default_context()
        conn = pg8000.native.Connection(
            user=partes["user"],
            password=partes["password"],
            host=partes["host"],
            port=partes["port"],
            database=partes["database"],
            timeout=PEDIDOS_TIMEOUT,
            **extra,
        )
        try:
            conn.run("SET statement_timeout = '5s'")
            linhas = conn.run(sql, **params)
            colunas = [c["name"] for c in (conn.columns or [])]
        finally:
            conn.close()
    except Exception as e:
        log(f"consulta de pedidos falhou: {type(e).__name__}: {e}")
        return None
    return [dict(zip(colunas, linha)) for linha in linhas]


# ---------------------------------------------------------------------------
# Catalogo de produtos
# ---------------------------------------------------------------------------
# O modelo 3B nao tem como decorar 6 mil itens (e preco muda todo dia). Entao o
# catalogo vive no banco e e consultado por busca normalizada: nome, grupo e
# sinonimos. O que sai daqui e sempre dado real; o modelo so entra depois, para
# frases que nenhuma regra cobre.
_catalogo = {"at": 0.0, "itens": [], "grupos": [], "erro": ""}
_catalogo_lock = threading.Lock()

PALAVRAS_VAZIAS = {
    "tem", "temos", "teria", "teriam", "ter", "vcs", "voces", "voce", "vc", "queria",
    "quero", "gostaria", "saber", "qual", "quais", "quanto", "quantos", "quanta",
    "custa", "custam", "preco", "precos", "valor", "valores", "de", "da", "do", "das",
    "dos", "para", "pra", "por", "com", "sem", "um", "uma", "uns", "umas", "o", "a",
    "os", "as", "e", "ou", "em", "no", "na", "nos", "nas", "meu", "minha", "seu",
    "sua", "ai", "aqui", "hoje", "agora", "favor", "oi", "ola", "bom", "dia", "boa",
    "tarde", "noite", "tudo", "bem", "obrigado", "obrigada", "existe", "existem",
    "vende", "vendem", "vender", "trabalha", "trabalham", "oferece", "oferecem",
    "produto", "produtos", "item", "itens", "opcao", "opcoes", "disponivel",
    "disponiveis", "estoque", "marca", "modelo", "tipo", "kit", "unidade", "que",
    "esta", "estao", "estou", "estamos", "sou", "sao", "era", "foi", "ser", "sendo",
    "tinha", "vai", "vou", "pode", "posso", "preciso", "precisa", "muito", "mais",
    "menos", "sobre", "onde", "quando", "como", "porque", "recomenda", "recomendam",
    "indicam", "indica", "sugere", "sugerem", "melhor", "boa", "bom", "aqui",
    # Intencao de preco/promocao: nao e nome de produto (sem isso "barata" virava
    # termo de busca e derrubava o casamento com o catalogo).
    "promocao", "promocoes", "promocional", "desconto", "descontos", "oferta",
    "ofertas", "barato", "barata", "baratos", "baratas", "caro", "cara",
    "caros", "caras", "conta",
}
# Variacoes irregulares (o casamento por comeco de palavra ja resolve plural).
SINONIMOS = {
    # "Special Dog" / "Special Cat": a marca usa o ingles e sem isso o produto so
    # casava pela categoria, entrando na frente dos de verdade numa lista por preco.
    "cao": ("caes", "cachorro", "cachorros", "dog", "dogs"),
    "caes": ("cao", "cachorro", "cachorros", "dog", "dogs"),
    "cachorro": ("cao", "caes", "cachorros", "dog", "dogs"),
    "cachorros": ("cao", "caes", "cachorro", "dog", "dogs"),
    "gato": ("gatos", "felino", "cat", "cats"),
    "gatos": ("gato", "felinos", "cat", "cats"),
    "peixe": ("aquario", "aquarismo"),
    "passaro": ("ave", "aves"),
    "roedor": ("hamster", "coelho", "porquinho"),
    "pulga": ("antipulgas", "pulgas"),
    "pulgas": ("antipulgas", "pulga"),
    "carrapato": ("antipulgas", "carrapaticida"),
    "verme": ("vermifugo", "vermifugos"),
    "remedio": ("medicamento", "medicamentos", "vermifugo", "antipulgas"),
    "antibiotico": ("medicamento", "medicamentos"),
}


def _catalogo_carregar(forcar=False):
    """Devolve a lista de produtos, recarregando do banco a cada CATALOGO_TTL.

    Nunca levanta excecao: sem banco o bot continua respondendo o resto (e o
    catalogo simplesmente nao e usado).
    """
    if not CATALOGO_DSN:
        return []
    agora = time.time()
    if not forcar and _catalogo["itens"] and agora - _catalogo["at"] < CATALOGO_TTL:
        return _catalogo["itens"]
    if not _catalogo_lock.acquire(blocking=False):
        return _catalogo["itens"]  # outra thread esta recarregando
    try:
        if not forcar and _catalogo["itens"] and time.time() - _catalogo["at"] < CATALOGO_TTL:
            return _catalogo["itens"]
        try:
            import pg8000.native
        except ImportError:
            _catalogo["erro"] = "pg8000 ausente"
            _catalogo["at"] = time.time()
            return []
        partes = _dsn_partes(CATALOGO_DSN)
        sql = (
            "SELECT id, nome, grupo, subgrupo, preco, preco_promocional, tem_promocao, "
            "estoque, promocao_inicio, promocao_fim, unidade_venda "
            "FROM produtos WHERE ativo IS NOT FALSE AND coalesce(nome, '') <> ''"
        )
        params = {}
        if CATALOGO_EMPRESA:
            sql += " AND empresa_id = :empresa"
            params["empresa"] = CATALOGO_EMPRESA
        sql += " ORDER BY nome"
        extra = {}
        if partes["sslmode"] in ("require", "verify-ca", "verify-full"):
            import ssl

            extra["ssl_context"] = ssl.create_default_context()
        conn = pg8000.native.Connection(
            user=partes["user"],
            password=partes["password"],
            host=partes["host"],
            port=partes["port"],
            database=partes["database"],
            timeout=PEDIDOS_TIMEOUT,
            **extra,
        )
        try:
            conn.run("SET statement_timeout = '10s'")
            linhas = conn.run(sql, **params)
            colunas = [c["name"] for c in (conn.columns or [])]
        finally:
            conn.close()
        itens = []
        grupos = {}
        for linha in linhas:
            dado = dict(zip(colunas, linha))
            nome = str(dado.get("nome") or "").strip()
            if not nome:
                continue
            grupo = str(dado.get("grupo") or "").strip()
            subgrupo = str(dado.get("subgrupo") or "").strip()
            try:
                preco = float(dado.get("preco") or 0)
            except (TypeError, ValueError):
                preco = 0.0
            promo = None
            if dado.get("tem_promocao"):
                try:
                    promo_bruto = float(dado.get("preco_promocional") or 0) or None
                except (TypeError, ValueError):
                    promo_bruto = None
                # Promocao vencida/futura ou "desconto" que cobra mais caro que o
                # preco normal fica de fora: o cliente ouve o preco da tabela.
                if _promo_vale(promo_bruto, preco, dado.get("promocao_inicio"), dado.get("promocao_fim")):
                    promo = promo_bruto
            try:
                estoque = float(dado.get("estoque") or 0)
            except (TypeError, ValueError):
                estoque = 0.0
            chave_grupo = _norm(grupo) or "sem grupo"
            grupos[chave_grupo] = grupos.get(chave_grupo, 0) + 1
            palavras = set(
                p for p in re.split(r"[^0-9a-z]+", _norm(nome)) if len(p) >= 3
            )
            # A especie da CATEGORIA ("RACAO CAES E GATOS", "AREIA PARA GATOS")
            # manda mais que a do sabor no nome.
            grupo_norm = chave_grupo + " " + _norm(subgrupo)
            palavras_grupo = set(
                p for p in re.split(r"[^0-9a-z]+", grupo_norm) if len(p) >= 3
            )
            itens.append(
                {
                    "id": str(dado.get("id") or "").strip(),
                    "unidade_venda": str(dado.get("unidade_venda") or "").strip(),
                    "nome": nome,
                    "grupo": grupo,
                    "subgrupo": subgrupo,
                    "preco": preco,
                    "promo": promo,
                    "estoque": estoque,
                    "palavras": palavras,
                    "animais": _animais(palavras),
                    "especies_grupo": _animais(palavras_grupo),
                    "especie_principal": _especie_principal(nome),
                    "pesos": _pesos_texto(nome),
                    "grupo_norm": grupo_norm,
                }
            )
        _catalogo.update(
            {
                "at": time.time(),
                "itens": itens,
                "grupos": [
                    {"nome": g, "total": n}
                    for g, n in sorted(grupos.items(), key=lambda kv: -kv[1])
                ],
                "erro": "",
            }
        )
        log(f"catalogo carregado: {len(itens)} produto(s), {len(grupos)} grupo(s)")
        return itens
    except Exception as e:
        _catalogo["at"] = time.time()  # evita tentar de novo a cada mensagem
        _catalogo["erro"] = f"{type(e).__name__}: {e}"
        log(f"catalogo indisponivel: {_catalogo['erro']}")
        return _catalogo["itens"]
    finally:
        _catalogo_lock.release()


def _catalogo_termos(texto):
    """Tokens uteis da mensagem (sem saudacao/verbo de compra), com sinonimos."""
    tokens = [
        t
        for t in re.split(r"[^0-9a-z]+", _norm(texto))
        if len(t) >= 3 and t not in PALAVRAS_VAZIAS
    ]
    alvo = []
    for t in tokens:
        alvo.append(t)
        alvo.extend(SINONIMOS.get(t, ()))
    return list(dict.fromkeys(alvo))


def _catalogo_grupos_termos(texto):
    """Cada palavra da mensagem vira um grupo (palavra + sinonimos)."""
    tokens = [
        t
        for t in re.split(r"[^0-9a-z]+", _norm(texto))
        if len(t) >= 3 and t not in PALAVRAS_VAZIAS
    ]
    grupos = []
    for t in tokens:
        # "20 kg" nao e palavra de busca: quem compara tamanho e _pesos_texto.
        if _termo_e_peso(t):
            continue
        grupo = list(dict.fromkeys([t, *SINONIMOS.get(t, ())]))
        if grupo not in grupos:
            grupos.append(grupo)
    return grupos


# --- tamanho/peso do produto -------------------------------------------------
# "racao special dog de 20 kilos" e "special dog 20kg" sao a MESMA pergunta. O
# token "20" sozinho era descartado (menos de 3 letras) e "kilos" nunca casa com
# "20Kg" do nome: a busca devolvia a marca inteira — com sache de 100 g no meio —
# e o cliente nao achava o saco de 20 kg. Aqui todo peso vira gramas e o filtro
# passa a ser numerico.
PESO_RE = re.compile(
    r"(?i)(?<![\d,.])(\d{1,3}(?:[.,]\d{1,2})?)\s*"
    r"(kg|kilos?|quilos?|quilogramas?|gramas?|g)\b"
)
TERMOS_PESO = {
    "kg", "kilo", "kilos", "quilo", "quilos", "quilograma", "quilogramas",
    "g", "grama", "gramas",
}
PESO_TOKEN_RE = re.compile(
    r"^\d{1,3}(?:[.,]\d{1,2})?(?:kg|kilos?|quilos?|quilogramas?|gramas?|g)$"
)


def _pesos_texto(texto):
    """Pesos citados no texto, normalizados em gramas (20 kg -> {20000})."""
    pesos = set()
    for bruto, unidade in PESO_RE.findall(_norm(texto)):
        try:
            valor = float(bruto.replace(",", "."))
        except ValueError:
            continue
        if 0 < valor <= 200:
            pesos.add(int(round(valor * (1000 if unidade.startswith("k") else 1))))
    return pesos


def _termo_e_peso(token):
    """Palavra que so diz o tamanho ("kg", "20kg", "kilos"): nao e nome de produto."""
    return token in TERMOS_PESO or bool(PESO_TOKEN_RE.match(token))


# Especie citada na mensagem x produto: evita devolver racao de peixe para quem
# pediu racao de cachorro (o casamento so por palavra fazia exatamente isso).
ANIMAIS = {
    "cao": ("cao", "caes", "cachorro", "cachorros", "cadelinha", "dog", "dogs", "canina", "canino"),
    "gato": ("gato", "gatos", "felino", "felinos", "cat", "cats"),
    "peixe": ("peixe", "peixes", "aquario", "aquarismo", "betta", "goldfish", "tartaruga"),
    "ave": ("ave", "aves", "passaro", "passaros", "calopsita", "periquito", "papagaio"),
    "roedor": ("roedor", "roedores", "hamster", "coelho", "coelhos", "porquinho", "gerbil"),
}


def _animais(palavras):
    return {a for a, termos in ANIMAIS.items() if any(t in palavras for t in termos)}


TERMOS_ANIMAIS = {t for termos in ANIMAIS.values() for t in termos}


def _especie_principal(nome):
    """Especie que aparece PRIMEIRO no nome: e a do produto, nao a do sabor.

    "Bongo Lata Gato Peixe" e racao de GATO com sabor peixe; "Racao Peixe
    Flutuante" e de peixe. Sem isso, pedir racao de peixe devolvia lata de gato.
    """
    norm = " " + _norm(nome) + " "
    melhor = None
    posicao = None
    for animal, termos in ANIMAIS.items():
        for termo in termos:
            achado = norm.find(" " + termo + " ")
            if achado < 0:
                achado = norm.find(" " + termo)
                if achado < 0:
                    continue
            if posicao is None or achado < posicao:
                posicao = achado
                melhor = animal
    return melhor


def _catalogo_buscar(texto, limite=None, sem_animais=False, pesos=None, ordem_preco=None):
    """Produtos cujo NOME casa com a mensagem, do mais relevante ao menos.

    sem_animais=True serve para problema ("meu gato esta com pulga"): a especie e
    so contexto, o que importa e o produto (antipulgas) — senao so apareceria o
    que tem "gato" no nome.
    """
    limite = limite or CATALOGO_MAX
    itens = _catalogo_carregar()
    if not itens:
        return []
    grupos = _catalogo_grupos_termos(texto)
    if sem_animais:
        grupos = [
            g
            for g in grupos
            if not any(t in TERMOS_ANIMAIS for t in g)
        ]
    if not grupos:
        return []
    quer_animal = _animais({t for g in grupos for t in g})
    # Tamanho pedido ("20 kg") so casa com item do mesmo peso: sache de 100 g nao
    # pode aparecer para quem pediu 20 kg, e vice-versa.
    pesos = _pesos_texto(texto) if pesos is None else pesos
    achados = []
    for it in itens:
        if pesos and not (pesos & it.get("pesos", set())):
            continue
        # Espécie diferente da pedida fica fora (produto sem espécie entra normal).
        if quer_animal and it["animais"] and not (quer_animal & it["animais"]):
            continue
        # Categoria do produto de outra especie: "racao de peixe" nao pode devolver
        # racao de gato/cachorro (que estava entrando pela palavra "peixe" do sabor).
        if quer_animal and it["especies_grupo"] and not (quer_animal & it["especies_grupo"]):
            continue
        # Nome cujo PRIMEIRO animal e outro (lata de gato sabor peixe) fica fora.
        if (
            quer_animal
            and it["especie_principal"]
            and it["especie_principal"] not in quer_animal
        ):
            continue
        acertos = 0
        pontos = 0
        for grupo in grupos:
            melhor = 0
            for termo in grupo:
                if termo in it["palavras"]:
                    melhor = 3
                    break
                if len(termo) >= 4 and any(p.startswith(termo) for p in it["palavras"]):
                    melhor = max(melhor, 2)
            if not melhor:
                # Nome do produto nao repete a categoria ("Golden Gatos Castrados"
                # nao diz "racao"); o grupo diz. Vale menos, mas conta como acerto.
                for termo in grupo:
                    if len(termo) >= 4 and termo in it["grupo_norm"]:
                        melhor = 1
                        break
            if melhor:
                acertos += 1
                pontos += melhor
        if pontos:
            # Posicao do termo PRINCIPAL no nome do produto: quem pede "areia" quer
            # areia ("AREIA EL GATON"), nao o "Tapete Coletor Areia" que so cita a
            # palavra. 99 = o termo nao esta no comeco.
            cabeca = 99
            no_nome = False
            for idx, palavra in enumerate(
                p for p in re.split(r"[^0-9a-z]+", _norm(it["nome"])) if p
            ):
                if any(
                    palavra == termo or (len(termo) >= 4 and palavra.startswith(termo))
                    for termo in grupos[0]
                ):
                    cabeca = idx
                    no_nome = True
                    break
            # SÓ quando o nome nao cita o termo a categoria decide: racao de marca
            # ("Golden Special...") nao repete "racao" no nome, mas o grupo diz.
            if not no_nome and any(
                len(termo) >= 4 and termo in it["grupo_norm"] for termo in grupos[0]
            ):
                cabeca = 0
            achados.append((acertos, pontos, cabeca, it))
    if not achados:
        return []
    todos = sorted(
        achados,
        key=lambda x: (-x[0], x[2], -x[1], -x[3]["estoque"], x[3]["nome"]),
    )
    melhor_acertos = max(a for a, _p, _c, _i in achados)
    # Quando a mensagem tem mais de uma palavra, fica so quem casa com todas
    # (ex.: "areia pipicat" nao devolve Mimocat/Kets).
    if melhor_acertos >= 2:
        achados = [x for x in todos if x[0] == melhor_acertos]
    else:
        achados = list(todos)
    if ordem_preco:
        # Lista por preco nao pode comecar pelo que casou so pela CATEGORIA
        # ("Cartazete Promocao ... R$ 0,02" virava a racao mais barata). Se o nome
        # do produto cita o termo pedido, so esses entram.
        diretos = [x for x in achados if x[1] >= 2]
        if len(diretos) >= 3:
            achados = diretos
        # "qual a mais barata": o preco manda, nao a posicao da palavra no nome.
        achados.sort(
            key=lambda x: (
                x[3]["preco"] <= 0,
                x[3]["preco"] if ordem_preco == "asc" else -x[3]["preco"],
                x[3]["nome"],
            )
        )
    vistos = set()
    resultado = []
    for _a, _p, _c, it in achados:
        chave = _norm(it["nome"])
        if chave in vistos:
            continue
        vistos.add(chave)
        resultado.append(it)
        if len(resultado) >= limite:
            break
    return resultado


def _catalogo_tem_item_do_assunto(texto, itens):
    """Confere se algum item achado casa com o substantivo pedido, nao so com a especie.

    "quanto custa antipulgas para gato" casava apenas com "gato" e devolvia sache e
    racao: preco real, produto errado — o cliente entende como preco do antipulgas.
    """
    termos = [
        t for t in _catalogo_termos(texto) if t not in TERMOS_ANIMAIS and len(t) >= 4
    ]
    if not termos:
        return True
    for it in itens:
        for termo in termos:
            if termo in it["palavras"] or any(
                p.startswith(termo) for p in it["palavras"]
            ):
                return True
            if termo in it["grupo_norm"]:
                return True
    return False


def _catalogo_categoria(texto, limite=None):
    """Itens de um grupo quando o cliente cita a categoria (ex.: 'pesca')."""
    limite = limite or CATALOGO_MAX
    itens = _catalogo_carregar()
    if not itens:
        return []
    # Especie sozinha nao e categoria: "antipulgas para gato" nao pode devolver a lista
    # inteira de racoes porque "gato" aparece em "RACAO CAES E GATOS".
    alvo = [t for t in _catalogo_termos(texto) if t not in TERMOS_ANIMAIS and len(t) >= 4]
    if not alvo:
        return []
    pesos = _pesos_texto(texto)
    achados = []
    for it in itens:
        if pesos and not (pesos & it.get("pesos", set())):
            continue
        if any(t in it["grupo_norm"] for t in alvo):
            achados.append(it)
    achados.sort(key=lambda it: (-it["estoque"], it["nome"]))
    return achados[:limite]


def _preco_texto(it):
    # Só usa a promoção se ela for menor que o preço da tabela (o cadastro pode ter
    # promoção antiga, com valor maior que o preço atual).
    valor = it["promo"] if it["promo"] and 0 < it["promo"] < it["preco"] else it["preco"]
    texto = _brl(valor)
    if not texto or valor <= 0:
        return ""
    if it["promo"] and it["preco"] > it["promo"]:
        return f"{texto} (promoção, de {_brl(it['preco'])})"
    return texto


def _formata_catalogo(itens, texto_busca="", sem_animais=False):
    """Uma linha por item.

    Tudo numa frase so ("A por R$ 1; B por R$ 2; ...") vira um bloco ilegivel no
    WhatsApp e no teste do app: o cliente nao acha o preco do item que quer.
    """
    linhas = []
    for it in itens:
        preco = _preco_texto(it)
        linha = "• " + it["nome"]
        if preco:
            linha += " — " + preco
        if USAR_ESTOQUE and it["estoque"] <= 0:
            linha += " (em falta)"
        linhas.append(linha)
    texto = "Temos:\n" + "\n".join(linhas)
    sem_estoque = [it["nome"] for it in itens if USAR_ESTOQUE and it["estoque"] <= 0]
    # A dica tem que pedir o que FALTA: quem ja disse a marca ("racao special dog")
    # nao precisa ouvir "me diz a marca".
    termos_produto = [
        t
        for t in _catalogo_termos(texto_busca or "")
        if t not in TERMOS_ANIMAIS and len(t) >= 4
    ]
    dica = (
        "me diz o tamanho (kg) que eu filtro"
        if len(termos_produto) >= 2
        else "me diz a marca ou o tamanho que eu filtro"
    )
    # Mostrar 10 e calar que existem outros faz o cliente achar que a loja so tem
    # aquilo. Diz quantos ficaram de fora.
    restantes = 0
    if texto_busca:
        total = len(_catalogo_buscar(texto_busca, limite=500, sem_animais=sem_animais))
        restantes = max(0, total - len(itens))
    if len(sem_estoque) == len(itens):
        texto += "\n\nNo momento está em falta, mas posso confirmar com a equipe."
    elif restantes:
        texto += f"\n\nTem mais {restantes} opções parecidas: {dica}."
    else:
        # Item em falta ja aparece marcado na propria linha: nao repete o nome.
        texto += "\n\nQuer algum desses?"
    return texto


NOMES_ANIMAIS = {
    "cao": "cão",
    "gato": "gato",
    "peixe": "peixe",
    "ave": "ave",
    "roedor": "roedor",
}


def _catalogo_promocoes(texto, limite=None):
    """Produtos com promocao VALIDA agora (promo < preco), do maior desconto ao menor.

    "tem promocao hoje?" listava o que tem a palavra "Promocao" no NOME
    (cartazete, brinquedo) em vez do que esta com desconto de verdade.
    """
    limite = limite or _limite_catalogo(texto)
    grupos = _catalogo_grupos_termos(texto)
    base = (
        _catalogo_buscar(texto, limite=500)
        if grupos
        else _catalogo_carregar()
    )
    promo = [it for it in base if it["promo"] and 0 < it["promo"] < it["preco"]]
    promo.sort(key=lambda it: (it["promo"] / it["preco"], -it["estoque"], it["nome"]))
    return promo[:limite]


def _pergunta_pet(texto, itens, cfg):
    """Texto de "para qual pet?" quando o preco depende da especie.

    "quanto custa a racao?" sem dizer o pet devolvia o preco da racao de peixe
    primeiro — preco real, produto errado. Nesse caso o bot pergunta antes.
    """
    # "qual a racao mais barata?" tambem depende da especie (peixe, ave, cao...).
    if not (MONEY_RE.search(texto) or PRECO_RE.search(texto)):
        return ""
    if _animais(set(_catalogo_termos(texto))):
        return ""
    # Espécies de TUDO que casa com a mensagem (não só dos itens que seriam
    # listados): senão "ração" perguntava só "ave e peixe" e omitia cão e gato.
    completos = _catalogo_buscar(texto, limite=50) or itens
    especies = {
        it["especie_principal"] for it in completos if it["especie_principal"]
    }
    if len(especies) < 2:
        return ""
    catalogo = cfg.get("catalogo") if isinstance(cfg, dict) else None
    texto_pet = ""
    if isinstance(catalogo, dict):
        texto_pet = str(catalogo.get("perguntar_pet") or "").strip()
    if not texto_pet:
        texto_pet = "Temos opções para {pets}. É para qual pet?"
    lista = [NOMES_ANIMAIS.get(e, e) for e in sorted(especies)]
    if "{pets}" in texto_pet:
        return texto_pet.replace("{pets}", _join(lista))
    return texto_pet


def _catalogo_resumo(cfg):
    """Frase de 'o que a loja tem' montada a partir dos grupos reais do banco."""
    _catalogo_carregar()
    cat = cfg.get("catalogo") or {}
    if not isinstance(cat, dict):
        cat = {}
    grupos = _catalogo["grupos"]
    mapa = {
        _norm(str(k)): str(v).strip() for k, v in (cat.get("categorias") or {}).items()
    }
    minimo = int(cat.get("minimo_grupo") or 10)
    rotulos = []
    for g in grupos:
        if g["total"] < minimo:
            continue
        rotulos.append(mapa.get(g["nome"], g["nome"]))
    if not rotulos:
        return ""
    resumo = str(cat.get("resumo") or "").strip() or CATALOGO_RESUMO
    return resumo.replace("{categorias}", _join(rotulos[:8]))


def _catalogo_quer_ver(texto):
    """'o que voces tem/vendem/oferecem' -> quer o panorama, nao um item."""
    return bool(
        re.search(
            r"(?i)(o que\s+(?:voc[eê]s?\s+)?(?:t[eê]m|vendem|oferecem|trabalham)|"
            r"quais\s+(?:produtos|itens|op[cç][oõ]es)|cat[aá]logo|"
            r"o que\s+tem\s+(?:a[ií]|na loja|de bom)|trabalham com o qu[eê])",
            texto or "",
        )
    )


def _catalogo_quer_item(texto):
    """Pergunta por item/preco ('tem racao?', 'quanto custa a areia?')."""
    return bool(
        re.search(
            r"(?i)(\btem\b|\bt[eê]m\b|\bvende\w*\b|\bteria\w*\b|\bquanto\s+(?:custa|custam|sai|fica)\b|"
            r"\bpre[cç]o\b|\bvalor\b|\bprocuro\b|\bprocurando\b|\bqueria\b|\bquero\b|\bcomprar\b|"
            r"\brecomenda\w*\b|\bindica\w*\b|\bsugere\w*\b|\btrabalha\w*\s+com\b)",
            texto or "",
        )
    )


def _catalogo_quer_lista(texto):
    """Pedido de lista ("quais special dog de 100g") mesmo sem dizer o produto.

    So vale junto com um tamanho: "meu cachorro tem 10 kg" e peso do pet, nao
    procura de produto.
    """
    return bool(
        re.search(
            r"(?i)\b(quais|op[cç][oõ]es|lista|mostra|mostrar|quero ver)\b", texto or ""
        )
    )


def _limite_catalogo(texto):
    """Cliente que pede "todas as opcoes" recebe a lista inteira, nao 10 itens."""
    if re.search(
        r"(?i)\b(todas?|todos?|complet[ao]s?|lista inteira)\b", texto or ""
    ):
        return CATALOGO_MAX_TUDO
    return CATALOGO_MAX


# Ultima busca de catalogo por conversa: o cliente diz a marca e, na mensagem
# seguinte, so o tamanho ("e de 20 kilos?"). Sem essa memoria a segunda
# mensagem perde a marca e o bot cai em "vou confirmar com a equipe".
_ultima_busca = {}
_ultima_busca_lock = threading.Lock()
CONTEXTO_BUSCA_SEG = int(os.getenv("BOT_CONTEXTO_SEG", "600"))


def _catalogo_com_contexto(jid, texto):
    """Completa um pedido que so traz o tamanho com a busca anterior da conversa."""
    with _ultima_busca_lock:
        anterior = _ultima_busca.get(jid or "")
    if not anterior or time.time() - anterior["at"] > CONTEXTO_BUSCA_SEG:
        return texto
    restante = [
        t
        for t in re.split(r"[^0-9a-z]+", _norm(texto))
        if t and len(t) >= 3 and t not in PALAVRAS_VAZIAS and not _termo_e_peso(t)
    ]
    if restante or not _pesos_texto(texto):
        return texto
    # O tamanho velho sai: "e de 15 kg" depois de "20 kg" tem que trocar o peso,
    # nao listar 15 e 20 juntos.
    base = PESO_RE.sub(" ", anterior["texto"])
    base = re.sub(
        r"(?i)\b(kg|kilos?|quilos?|quilogramas?|gramas?)\b", " ", base
    )
    return (re.sub(r"\s+", " ", base).strip() + " " + texto).strip()


def _lembrar_busca(jid, texto):
    with _ultima_busca_lock:
        _ultima_busca[jid or ""] = {"texto": texto, "at": time.time()}


# ---------------------------------------------------------------------------
# Venda do inicio ao fim
# ---------------------------------------------------------------------------
# O bot ja respondia preco e disponibilidade, mas nao tinha compra: o cliente
# via "Quer algum desses?", respondia "sim" e caia no texto de fora do tema —
# a venda morria ali. Este bloco lembra o que foi oferecido e conduz o pedido:
# quantidade -> retirada/entrega -> pagamento -> resumo com total e Pix.
VENDA_TTL = int(os.getenv("BOT_VENDA_TTL", "1800"))
CHAVE_PIX = os.getenv("BOT_CHAVE_PIX", "").strip()

# Confirmacao curta e sozinha na mensagem ("sim", "quero", "pode ser").
# Aceita as formas que o cliente realmente escreve: "desejo sim", "sim quero",
# "quero comprar", "eu desejo", "sim por favor" — antes so "sim" no comeco
# entrava, e "desejo sim" caia no texto de fora do tema.
SIM_RE = re.compile(
    r"(?i)^\s*(?:s[ai]*m+|s|claro|quero|desejo|gostaria|eu\s+(?:quero|desejo)|vou\s+querer|"
    r"compro|pode(?:\s+ser)?|manda|bora|isso|ess[ae]|est[ae]|aquele|aquela|aham|positivo|"
    r"confirmo|confirmado|fechado|beleza|blz|ok|okay|t[aá]\s+bom)"
    r"(?:[\s,]+(?:sim|mesmo|mesma|ess[ae]|est[ae]|aquele|aquela|exato|certinho|quero|"
    r"querer|vou|vamos|levar|pegar|ficar|comprar|adquirir|mandar|manda|enviar|"
    r"por\s+favor|pf|ele|ela|isso|a[ií]|tamb[eé]m|tb|ok|obrigad[oa]))*[.!]*\s*$"
)
NAO_RE = re.compile(
    r"(?i)(\bn[aã]o\b|deixa\s+pra\s+depois|desist|cancel|n[aã]o\s+quero|"
    r"outra\s+hora|agora\s+n[aã]o)"
)
QTD_RE = re.compile(
    r"(?i)^\s*(\d{1,5}(?:[.,]\d{1,3})?)\s*"
    r"(kg|kilos?|quilos?|quilogramas?|gramas?|g|unidades?|un|caixas?|pacotes?|"
    r"sacos?|litros?|l)?\b"
)
# Duvida sobre um pedido QUE JA EXISTE (status, rastreio, numero): nao pode ser
# sequestrada pelo pedido em andamento — a consulta continua valendo.
PEDIDO_ACOMPANHAR_RE = re.compile(
    r"(?i)(\bstatus\b|\bmeus?\s+pedidos?|\bpedido\s+(?:n[uú]mero|n[ºo]\b)|"
    r"rastre\w*|\bonde\s+(?:est[aá]|anda)\b|\bj[aá]\s+(?:chegou|saiu)\b|"
    r"previs[aã]o|em\s+andamento|foi\s+entregue|est[aá]\s+pago|\bped[-\s]?\d{2,6}\b)"
)
RETIRADA_RE = re.compile(
    r"(?i)(retir\w*|vou\s+buscar|buscar\s+na\s+loja|pegar\s+na\s+loja|na\s+loja|"
    r"passo\s+a[ií]|presencial)"
)
ENTREGA_RE = re.compile(
    r"(?i)(entreg\w*|receber\s+em\s+casa|na\s+minha\s+casa|domic[ií]lio|motoboy|frete)"
)
# "quero essa racao" depois da lista: intencao de compra que nomeia o item com
# pronome ("essa/esse"). Nao e confirmacao curta do SIM_RE nem busca nova.
QUERO_ITEM_RE = re.compile(
    r"(?i)^\s*(?:eu\s+)?(?:quero|queria|gostaria|vou\s+querer|vou\s+levar|vou\s+pegar|"
    r"vou\s+ficar\s+com|quero\s+levar|pode\s+separar|separ[ae]\w*|manda|me\s+manda|"
    r"me\s+v[êe])\b"
)
# Palavras que nao sao nome de produto na hora de escolher o item da compra.
VAZIAS_VENDA = {
    "sim", "claro", "quero", "desejo", "vou", "querer", "compro", "pode", "ser", "mandar",
    "manda", "bora", "isso", "mesmo", "aham", "positivo", "confirmo", "confirmado",
    "fechado", "beleza", "blz", "ok", "okay", "tambem", "tb", "entao", "por", "favor",
    # "sim esse mesmo vou querer": estas palavras confirmam o item, nao o nomeiam.
    "esse", "essa", "este", "esta", "aquele", "aquela", "exato", "certinho",
    "vamos", "pegar", "ficar", "ele", "ela",
}

_ofertas = {}
_ofertas_lock = threading.Lock()
_vendas = {}
_vendas_lock = threading.Lock()
# Ultima resposta enviada ao cliente. Serve para o "sim"/"desejo adquirir" achar
# o item quando quem ofereceu foi o modelo ("O Special Dog Kg esta disponivel..."),
# que nao passa pela lista do catalogo e por isso nao ficava em _ofertas.
_ultima_resposta = {}
_ultima_resposta_lock = threading.Lock()


def _venda_cfg(cfg):
    venda = cfg.get("venda") if isinstance(cfg, dict) else None
    return venda if isinstance(venda, dict) else {}


def _venda_texto(cfg, chave, padrao):
    texto = str(_venda_cfg(cfg).get(chave) or "").strip()
    return texto or padrao


def _venda_pix(cfg):
    return str(_venda_cfg(cfg).get("chave_pix") or "").strip() or CHAVE_PIX


def _venda_preco(item):
    """Preco que o cliente ouve: promocao valida manda, senao o da tabela."""
    try:
        preco = float(item.get("preco") or 0)
        promo = float(item.get("promo") or 0)
    except (TypeError, ValueError):
        return 0.0
    return promo if 0 < promo < preco else preco


def _venda_por_peso(nome):
    """Produto vendido a granel: o preco do cadastro e por quilo."""
    return bool(
        re.search(r"(?i)\b(kg|kilos?|quilos?|quilogramas?)\b", nome or "")
    )


def _venda_item_por_peso(item):
    """Unidade de venda do cadastro manda; sem ela, o nome (\"... Kg\") decide."""
    unidade = str(item.get("unidade_venda") or "").strip().lower()
    if unidade:
        return unidade in ("kg", "kilo", "quilo", "quilograma")
    return _venda_por_peso(item.get("nome"))


def _oferta_lembrar(jid, itens):
    """Guarda o que acabou de ser oferecido: o "sim" do cliente aponta para isso."""
    lista = [it for it in (itens or []) if it.get("nome")]
    if not lista:
        return
    with _ofertas_lock:
        _ofertas[jid or ""] = {"itens": lista, "at": time.time()}


def _oferta_itens(jid):
    with _ofertas_lock:
        oferta = _ofertas.get(jid or "")
    if not oferta or time.time() - oferta["at"] > VENDA_TTL:
        return []
    return oferta["itens"]


def _oferta_destacar(jid, texto):
    """Marca o item que a ULTIMA resposta citou: o "sim" seguinte e sobre ele.

    Sem isso, cliente que ouve "O Special Dog Kg estah por R$ 8,90, deseja
    adquirir?" e responde "sim" ainda cairia no texto de fora do tema, porque a
    lista oferecida tinha varios itens.
    """
    itens = _oferta_itens(jid)
    if not itens:
        return
    norma = _norm(texto)
    achados = [it for it in itens if _norm(it["nome"]) in norma]
    if len(achados) != 1:
        return
    with _ofertas_lock:
        oferta = _ofertas.get(jid or "")
        if oferta:
            oferta["destaque"] = achados[0]
            oferta["at"] = time.time()


def _venda_escolher(jid, texto):
    """Item da compra: o que o cliente nomeou agora ou o unico que foi oferecido."""
    itens = _oferta_itens(jid)
    if not itens:
        return None
    termos = {
        t
        for t in re.split(r"[^0-9a-z]+", _norm(texto))
        if len(t) >= 3 and t not in PALAVRAS_VAZIAS and t not in VAZIAS_VENDA
    }
    if termos:
        casados = [
            it for it in itens if termos & set(it.get("palavras") or set())
        ]
        if len(casados) == 1:
            return casados[0]
        if casados:
            # Mais de um produto com a palavra (dois sabores, dois tamanhos):
            # quem escolhe e o cliente, nao o bot.
            return None
    with _ofertas_lock:
        oferta = _ofertas.get(jid or "") or {}
    if oferta.get("destaque"):
        return oferta["destaque"]
    return itens[0] if len(itens) == 1 else None


# Peso/embalagem nao distingue o produto: "magnus todo dia carne" e o item
# "Magnus Todo Dia Carne kg" (vendido a granel).
UNIDADES_VENDA = {
    "kg", "kilo", "kilos", "quilo", "quilos", "quilograma", "quilogramas",
    "g", "gr", "grama", "gramas", "ml", "l", "lt", "litro", "litros",
    "un", "unid", "unidade", "unidades", "cx", "caixa", "caixas", "pct",
    "pacote", "pacotes", "saco", "sacos", "kit",
}


def _venda_tokens(texto):
    """Palavras normalizadas da mensagem/nome, sem descartar numero curto ("15")."""
    return {t for t in re.split(r"[^0-9a-z]+", _norm(texto or "")) if t}


def _venda_termos(texto):
    """Palavras uteis da mensagem (sem verbos de compra nem preposicoes)."""
    return {
        t
        for t in _venda_tokens(texto)
        if (len(t) >= 3 or t.isdigit())
        and t not in PALAVRAS_VAZIAS
        and t not in VAZIAS_VENDA
        and t not in TERMOS_ANIMAIS
    }


def _venda_nome_na_lista(jid, texto):
    """Casa a mensagem com o que o bot acabou de oferecer -> (item, parecidos).

    Depois de "tem magnus" (lista de 10 itens), o cliente responde "magnus todo
    dia carne": mensagem sem verbo, sem preco e sem "sim" caia no texto de fora
    do tema ("Por aqui eu ajudo com produtos e servicos...") e a venda morria.
    `item` so vem quando a mensagem cobre o nome inteiro do produto (e um so);
    senao `parecidos` traz os candidatos para o bot perguntar qual.
    """
    itens = _oferta_itens(jid)
    if not itens:
        return None, []
    termos = _venda_termos(texto)
    if not termos:
        return None, []
    achados = []
    for it in itens:
        nome_tokens = _venda_tokens(it.get("nome") or "")
        if not termos <= nome_tokens:
            continue
        # Sobra do nome que o cliente nao disse (sabor, porte, tamanho). Sigla
        # curta ("AD", "UN") e especie ("Cat") nao distinguem o produto.
        extras = {
            t
            for t in nome_tokens
            if (len(t) >= 3 or t.isdigit())
            and t not in termos
            and t not in PALAVRAS_VAZIAS
            and t not in UNIDADES_VENDA
            and t not in TERMOS_ANIMAIS
        }
        achados.append(
            (
                len(extras),
                -float(it.get("estoque") or 0),
                len(it.get("nome") or ""),
                it,
            )
        )
    if not achados:
        return None, []
    achados.sort(key=lambda a: (a[0], a[1], a[2]))
    exatos = [a[3] for a in achados if a[0] == 0]
    if len(exatos) == 1:
        return exatos[0], []
    return None, [a[3] for a in achados]


def _lembrar_resposta(jid, texto):
    with _ultima_resposta_lock:
        _ultima_resposta[jid or ""] = {"texto": texto or "", "at": time.time()}


def _ultima_resposta_texto(jid):
    with _ultima_resposta_lock:
        dado = _ultima_resposta.get(jid or "")
    if not dado or time.time() - dado["at"] > VENDA_TTL:
        return ""
    return dado["texto"]


def _venda_item_da_resposta(jid):
    """Item que a ULTIMA resposta do bot ofereceu.

    Quando quem oferece e o modelo, a oferta nao passa por _oferta_lembrar e o
    "sim"/"desejo adquirir" seguinte nao tinha item: caia no texto de fora do tema
    e a venda morria na confirmacao. Aqui o nome do produto citado na propria
    resposta e procurado no catalogo.
    """
    texto = _ultima_resposta_texto(jid)
    if not texto:
        return None
    norma = " " + _norm(texto) + " "
    achados = []
    for it in _catalogo_buscar(texto, limite=500):
        nome = _norm(it.get("nome") or "").strip()
        if nome and nome in norma:
            achados.append(it)
    if not achados:
        return None
    # Nome mais longo e o mais especifico; empate, o que tem estoque.
    achados.sort(key=lambda it: (-len(it["nome"]), -float(it.get("estoque") or 0)))
    return achados[0]


def _venda_abrir(jid, item, cfg, nome=""):
    """Abre a compra do item (a primeira pergunta e a quantidade).

    Devolve None quando o item nao pode ser vendido (sem estoque e a loja usa
    estoque). Usado pelo "sim" da oferta e pelo "quero fazer um pedido".
    """
    if USAR_ESTOQUE and float(item.get("estoque") or 0) <= 0:
        return None
    por_peso = _venda_item_por_peso(item)
    _venda_guardar(
        jid,
        {
            "at": time.time(),
            "etapa": "quantidade",
            "item": item,
            "por_peso": por_peso,
            "quantidade": 0.0,
            "total": 0.0,
            "retirada": False,
            "endereco": "",
            "pagamento": "",
            "nome_cliente": (nome or "").strip(),
            "telefone": _so_digitos(str(jid or "").split("@")[0]),
        },
    )
    unidade_texto = "quilos" if por_peso else "unidades"
    return _fill(
        _venda_texto(
            cfg,
            "quantidade",
            "Ótimo! Quanto você quer de {produto}? Pode mandar em {unidade}.",
        )
        .replace("{unidade}", unidade_texto)
        .replace("{produto}", item["nome"])
    )


def _venda_sessao(jid):
    with _vendas_lock:
        sessao = _vendas.get(jid or "")
        if sessao and time.time() - sessao["at"] > VENDA_TTL:
            _vendas.pop(jid or "", None)
            return None
        return sessao


def _venda_guardar(jid, sessao):
    sessao["at"] = time.time()
    with _vendas_lock:
        _vendas[jid or ""] = sessao


def _venda_encerrar(jid):
    with _vendas_lock:
        _vendas.pop(jid or "", None)
    with _ofertas_lock:
        _ofertas.pop(jid or "", None)


def _venda_numero(texto):
    """Quantidade digitada: "2", "2 kg", "500 g", "meio quilo". -> (valor, unidade)"""
    texto = (texto or "").strip()
    if re.search(r"(?i)\bmei[oa]\b", texto):
        return 0.5, "kg"
    if re.search(r"(?i)^\s*(?:um|uma)\s*$", texto):
        return 1.0, ""
    achado = QTD_RE.match(texto)
    if not achado:
        return None, ""
    try:
        valor = float(achado.group(1).replace(",", "."))
    except ValueError:
        return None, ""
    return valor, (achado.group(2) or "").lower()


def _venda_quantidade(valor, unidade, por_peso):
    """Normaliza a quantidade: peso vira quilo, o resto vira unidade inteira."""
    if por_peso:
        if unidade.startswith("g"):  # gramas: 500 g = 0,5 kg
            return valor / 1000.0
        return valor  # kg, quilo... e numero solto ("2") = 2 kg
    if valor != int(valor):
        return None
    return float(int(valor))


def _venda_pagamento(texto, cfg):
    """Forma de pagamento citada, no vocabulario do negocio.json.

    So aceita quando TODAS as palavras que distinguem a forma aparecem: "cartao"
    sozinho nao e credito nem debito (antes "cartao de credito" caia em debito).
    """
    formas = [str(f).strip() for f in (cfg.get("formas_pagamento") or []) if str(f).strip()]
    norma = " " + _norm(texto) + " "
    for forma in formas:
        chave = _norm(forma)
        if not chave:
            continue
        if chave in norma:
            return forma
        partes = [p for p in re.split(r"[^0-9a-z]+", chave) if len(p) >= 4]
        if partes and all(p in norma for p in partes):
            return forma
    if "pix" in norma:
        return "Pix"
    if re.search(r"(?i)\b(dinheiro|esp[eé]cie|nota)\b", texto or ""):
        return "dinheiro"
    return ""


def _venda_resumo(sessao, cfg, numero=""):
    """Resumo do pedido: numero, item, quantidade, total, entrega e pagamento."""
    item = sessao["item"]
    por_peso = sessao["por_peso"]
    qtd = sessao["quantidade"]
    if por_peso:
        qtd_texto = (
            f"{qtd:.3f}".rstrip("0").rstrip(".").replace(".", ",") + " kg"
        )
    else:
        qtd_texto = f"{int(qtd)} " + ("unidade" if int(qtd) == 1 else "unidades")
    total = _brl(sessao["total"]) or ""
    if sessao.get("retirada"):
        entrega = "Retirada na loja"
    else:
        entrega = "Entrega: " + (sessao.get("endereco") or "endereço a confirmar")
    pagamento = sessao.get("pagamento") or "a combinar"
    pix = ""
    if _norm(pagamento).startswith("pix"):
        chave = _venda_pix(cfg)
        pix = (
            f"Pix: {chave}"
            if chave
            else "A equipe te manda a chave Pix por aqui."
        )
    nome_cli = (sessao.get("nome_cliente") or "").strip()
    telefone = (sessao.get("telefone") or "").strip()
    linhas = [
        f"• Pedido {numero}" if numero else "",
        f"• Cliente: {nome_cli}" if nome_cli else "",
        f"• Telefone: {telefone}" if telefone else "",
        f"• {item['nome']}",
        f"• {qtd_texto}",
        f"• Total: {total}" if total else "",
        f"• {entrega}",
        f"• Pagamento: {pagamento}",
        f"• {pix}" if pix else "",
    ]
    corpo = "\n".join(linha for linha in linhas if linha)
    rodape = _venda_texto(
        cfg,
        "resumo",
        "Já anotei seu pedido e passei para a equipe confirmar e separar. "
        "Qualquer coisa é só chamar por aqui.",
    )
    return corpo + "\n\n" + rodape


def _venda_continuar(jid, text, cfg, nome=""):
    """Conduz a compra em andamento. Devolve (resposta, origem, detalhe) ou None.

    Etapas: quantidade -> retirada/entrega (-> endereco) -> pagamento -> resumo.
    Sem sessao, um "sim" depois da oferta ABRE a compra: e exatamente o ponto em
    que o bot se perdia.
    """
    texto = (text or "").strip()
    sessao = _venda_sessao(jid)

    # Pergunta sobre pedido que ja existe ("qual o status do meu pedido?",
    # "meu pedido PED-1177") segue para a consulta de pedidos: sem esta saida o
    # bot respondia "quanto voce quer?" para quem so queria saber do pedido.
    # A sessao continua guardada para o cliente retomar de onde parou.
    if PEDIDO_ACOMPANHAR_RE.search(texto):
        if sessao:
            _venda_guardar(jid, sessao)
        return None

    if sessao:
        if NAO_RE.search(texto) and _venda_numero(texto)[0] is None:
            _venda_encerrar(jid)
            return (
                _fill(
                    _venda_texto(
                        cfg,
                        "cancelado",
                        "Sem problema! Se precisar de outra coisa é só chamar por aqui.",
                    )
                ),
                "venda",
                "pedido cancelado pelo cliente",
            )
        item = sessao["item"]
        por_peso = sessao["por_peso"]
        etapa = sessao["etapa"]

        if etapa == "quantidade":
            valor, unidade = _venda_numero(texto)
            quantidade = (
                _venda_quantidade(valor, unidade, por_peso) if valor else None
            )
            if not quantidade or quantidade <= 0:
                unidade_texto = "quilos" if por_peso else "unidades"
                return (
                    _fill(
                        _venda_texto(
                            cfg,
                            "quantidade_ajuda",
                            "Me diz só a quantidade de {produto}, em {unidade}.",
                        )
                        .replace("{unidade}", unidade_texto)
                        .replace("{produto}", item["nome"])
                    ),
                    "venda",
                    "quantidade invalida",
                )
            estoque = float(item.get("estoque") or 0)
            if USAR_ESTOQUE and estoque <= 0:
                # Produto sem estoque nao segue para o pedido (antes o zero era
                # lido como "sem controle de estoque" e a venda passava).
                _venda_encerrar(jid)
                return _venda_sem_estoque(cfg, item)
            if USAR_ESTOQUE and quantidade > estoque:
                limite = (
                    f"{estoque:g} kg".replace(".", ",")
                    if por_peso
                    else f"{int(estoque)} unidade(s)"
                )
                _venda_guardar(jid, sessao)
                return (
                    _fill(
                        f"Tenho {limite} de {item['nome']} em estoque agora. "
                        "Quanto você quer?"
                    ),
                    "venda",
                    "quantidade acima do estoque",
                )
            sessao["quantidade"] = quantidade
            sessao["total"] = round(_venda_preco(item) * quantidade, 2)
            sessao["etapa"] = "entrega"
            _venda_guardar(jid, sessao)
            total_texto = _brl(sessao["total"]) or ""
            return (
                _fill(
                    (
                        f"Fechado: {item['nome']} por {total_texto}.\n\n"
                        if total_texto
                        else ""
                    )
                    + _venda_texto(
                        cfg, "entrega", "Quer retirar na loja ou prefere entrega?"
                    )
                ),
                "venda",
                "quantidade anotada",
            )

        if etapa == "entrega":
            if RETIRADA_RE.search(texto):
                sessao["retirada"] = True
                sessao["etapa"] = "pagamento"
                _venda_guardar(jid, sessao)
                return _venda_pedir_pagamento(cfg)
            if ENTREGA_RE.search(texto):
                sessao["retirada"] = False
                sessao["etapa"] = "endereco"
                _venda_guardar(jid, sessao)
                return (
                    _fill(
                        _venda_texto(
                            cfg,
                            "endereco",
                            "Me manda o endereço completo, com o ponto de referência, "
                            "que eu já passo para a entrega.",
                        )
                    ),
                    "venda",
                    "entrega: pedir endereco",
                )
            return (
                _fill(
                    _venda_texto(cfg, "entrega", "Quer retirar na loja ou prefere entrega?")
                ),
                "venda",
                "entrega indefinida",
            )

        if etapa == "endereco":
            if len(texto) < 8:
                return (
                    _fill(
                        _venda_texto(
                            cfg,
                            "endereco",
                            "Me manda o endereço completo, com o ponto de referência, "
                            "que eu já passo para a entrega.",
                        )
                    ),
                    "venda",
                    "endereco incompleto",
                )
            sessao["endereco"] = texto[:200]
            sessao["etapa"] = "pagamento"
            _venda_guardar(jid, sessao)
            return _venda_pedir_pagamento(cfg)

        if etapa == "nome":
            nome_cli = str(texto or "").strip()[:80]
            if len(nome_cli) < 2:
                return (
                    _fill("Me diz seu nome completo, por favor."),
                    "venda",
                    "nome invalido",
                )
            sessao["nome_cliente"] = nome_cli
            # Grava o pedido agora que temos nome.
            numero = criar_pedido_whatsapp(jid, sessao, cfg, nome=nome_cli)
            resposta = _venda_resumo(sessao, cfg, numero=numero or "")
            _venda_encerrar(jid)
            return (
                _fill(resposta),
                "venda",
                f"pedido {numero} gravado" if numero else "pedido sem gravar",
            )

        if etapa == "pagamento":
            pagamento = _venda_pagamento(texto, cfg)
            if not pagamento:
                return _venda_pedir_pagamento(cfg)
            sessao["pagamento"] = pagamento
            # Telefone vem do WhatsApp (jid). Nome: do pushName ou do que o
            # cliente informar. Se nao tiver, pede antes de gravar o pedido.
            nome_cli = (nome or sessao.get("nome_cliente") or "").strip()
            if nome_cli:
                sessao["nome_cliente"] = nome_cli
            if not nome_cli:
                sessao["etapa"] = "nome"
                _venda_guardar(jid, sessao)
                return (
                    _fill(
                        "Me diz seu nome completo, por favor, para eu registrar o pedido."
                    ),
                    "venda",
                    "pedir nome do cliente",
                )
            # O pedido fechado vira pedido DE VERDADE na tabela `pedidos` (tela
            # de Pedidos do app). Sem banco, o resumo sai igual e a equipe
            # registra na mao: nunca inventamos um numero que nao existe.
            numero = criar_pedido_whatsapp(jid, sessao, cfg, nome=nome_cli)
            resposta = _venda_resumo(sessao, cfg, numero=numero or "")
            base = f"{sessao['item']['nome']} x {sessao['quantidade']:g}"
            _venda_encerrar(jid)
            return (
                _fill(resposta),
                "venda",
                f"pedido {numero} gravado: {base}" if numero else f"pedido sem gravar: {base}",
            )

    # Sem sessao: confirmacao curta depois da oferta abre a compra.
    if SIM_RE.match(texto):
        item = _venda_escolher(jid, texto)
        if item is None and not _oferta_itens(jid):
            # A oferta veio do modelo, nao da lista do catalogo.
            item = _venda_item_da_resposta(jid)
        if not item:
            return None
        if USAR_ESTOQUE and float(item.get("estoque") or 0) <= 0:
            # Oferta sem estoque nao vira pedido: o cliente ouve que esta em falta.
            return _venda_sem_estoque(cfg, item)
        resposta = _venda_abrir(jid, item, cfg, nome=nome)
        if not resposta:
            return None
        return resposta, "venda", "compra iniciada"
    # "quero esse/essa/este produto/item/racao": intencao de compra que nomeia o
    # item com pronome. Cobre o caso em que o bot ofereceu um produto ("voce
    # gostaria de comprar esse produto?") e o cliente responde "quero esse".
    if QUERO_ITEM_RE.match(texto):
        item = _venda_escolher(jid, texto)
        if item is None:
            item = _venda_item_da_resposta(jid)
        if item is not None:
            nomes_item = _venda_tokens(item.get("nome") or "") | set(
                item.get("palavras") or ()
            )
            termos_msg = {
                t
                for t in _venda_tokens(texto)
                if (len(t) >= 3 or t.isdigit())
                and t not in PALAVRAS_VAZIAS
                and t not in VAZIAS_VENDA
                and t not in UNIDADES_VENDA
            }
            if termos_msg and not (termos_msg <= nomes_item):
                item = None
        if item is not None:
            if USAR_ESTOQUE and float(item.get("estoque") or 0) <= 0:
                return _venda_sem_estoque(cfg, item)
            resposta = _venda_abrir(jid, item, cfg, nome=nome)
            if resposta:
                return resposta, "venda", f"compra iniciada: {item['nome']}"
    # Lista com UM item e "quero essa racao": e a compra daquele item. A busca do
    # catalogo rodava antes, reabria a lista inteira de racoes e o cliente repetia
    # a escolha sem a venda comecar (o bot parecia perdido).
    oferta = _oferta_itens(jid)
    if len(oferta) == 1 and len(texto) <= 60 and QUERO_ITEM_RE.match(texto):
        item = oferta[0]
        nomes_item = _venda_tokens(item.get("nome") or "") | set(
            item.get("palavras") or ()
        )
        # Termos do pedido mantendo a especie ("gato"): "quero racao de gato"
        # nao compra o potinho do peixe que esta na tela.
        termos_msg = {
            t
            for t in _venda_tokens(texto)
            if (len(t) >= 3 or t.isdigit())
            and t not in PALAVRAS_VAZIAS
            and t not in VAZIAS_VENDA
            and t not in UNIDADES_VENDA
        }
        if termos_msg <= nomes_item:
            if USAR_ESTOQUE and float(item.get("estoque") or 0) <= 0:
                return _venda_sem_estoque(cfg, item)
            resposta = _venda_abrir(jid, item, cfg, nome=nome)
            if resposta:
                return resposta, "venda", f"compra iniciada: {item['nome']}"
    return None


def _venda_sem_estoque(cfg, item):
    """Resposta para produto zerado no estoque: nunca abre pedido. """
    texto = _venda_texto(
        cfg,
        "sem_estoque",
        "No momento {produto} está em falta. Vou confirmar com a equipe e já te "
        "respondo por aqui.",
    )
    return (
        _fill(texto.replace("{produto}", item["nome"])),
        "venda",
        f"sem estoque: {item['nome']}",
    )


def _venda_pedir_pagamento(cfg):
    formas = [str(f).strip() for f in (cfg.get("formas_pagamento") or []) if str(f).strip()]
    lista = _join(formas)
    padrao = "Como prefere pagar?"
    if lista:
        padrao = "Como prefere pagar? Aceitamos " + lista + "."
    texto = _venda_texto(cfg, "pagamento", padrao)
    if "{formas}" in texto:
        texto = texto.replace("{formas}", lista or "as formas que a equipe confirmar")
    return (
        _fill(texto),
        "venda",
        "pedir forma de pagamento",
    )


# ---------------------------------------------------------------------------
# Pedido de verdade no banco (aparece na tela de Pedidos do app)
# ---------------------------------------------------------------------------
# O pedido fechado no WhatsApp ficava so no log do bot. Agora ele e gravado na
# tabela `pedidos` (a mesma do PDV e do e-commerce), com numero PED-, itens,
# pagamento e entrega: a equipe ve na tela de Pedidos e segue o fluxo normal.
PEDIDOS_GRAVAR = os.getenv("BOT_PEDIDOS_GRAVAR", "1").strip().lower() not in (
    "0",
    "nao",
    "não",
    "false",
    "",
)
BOT_OPERADOR = os.getenv("BOT_OPERADOR", "Bot WhatsApp").strip() or "Bot WhatsApp"
# (trecho normalizado, tipo do enum TipoPagamento, guarda o nome da forma)
PAGAMENTO_TIPOS = (
    ("pix", "pix", False),
    ("debito", "cartaoDebito", False),
    ("credito", "cartaoCredito", False),
    ("dinheiro", "dinheiro", False),
    ("especie", "dinheiro", False),
    ("refeicao", "alimentacao", True),
    ("alimentacao", "alimentacao", True),
    ("boleto", "boleto", False),
    ("transferencia", "transferencia", False),
)


def _venda_item_json(sessao):
    """Item no formato de `Pedido.produtos` (ItemPedido.fromMap do app)."""
    item = sessao["item"]
    por_peso = sessao["por_peso"]
    quantidade = float(sessao["quantidade"])
    unidade = str(item.get("unidade_venda") or "").strip()
    if not unidade:
        unidade = "kg" if por_peso else "unidade"
    return {
        "id": str(item.get("id") or uuid.uuid4()),
        "nome": item["nome"],
        "quantidade": round(quantidade, 3),
        "preco": round(_venda_preco(item), 2),
        "observacao": None,
        "idVariacao": None,
        "fornecedorNome": item.get("fornecedor_nome") or None,
        "vendedorId": None,
        "vendedorNome": None,
        "adicionais": [],
        "unidadeVenda": unidade,
        "quantidadeBaixa": round(quantidade, 3),
        "precoSemPromocao": round(float(item.get("preco") or 0), 2),
        "isBonus": False,
        "is_bonus": False,
    }


def _venda_pagamento_json(nome, valor):
    """Pagamento no formato de `Pedido.pagamentos` (PagamentoPedido.fromMap)."""
    chave = _norm(nome)
    tipo, nome_forma = "outro", (nome or "outro")
    for termo, tipo_enum, guarda_nome in PAGAMENTO_TIPOS:
        if termo in chave:
            tipo = tipo_enum
            nome_forma = (nome or tipo) if guarda_nome else None
            break
    return {
        "id": str(uuid.uuid4()),
        "tipo": tipo,
        "tipoOriginal": None,
        "nomeForma": nome_forma,
        "valor": round(float(valor or 0), 2),
        "parcelas": None,
        "numeroParcela": None,
        "parcelamentoId": None,
        "dataVencimento": None,
        "recebido": False,
        "dataRecebimento": None,
        "nomePagador": None,
        "observacao": None,
        "valorRecebido": None,
        "troco": None,
        "desconto": None,
        "acrescimo": None,
    }


def _venda_delivery_json(sessao, agora):
    """Entrega no formato de `Pedido.delivery_info` (DeliveryInfo.fromMap)."""
    if sessao.get("retirada"):
        return None
    return {
        "id": str(uuid.uuid4()),
        "enderecoId": None,
        "logradouro": sessao.get("endereco") or "",
        "numero": "",
        "bairro": "",
        "cidade": "",
        "uf": "",
        "cep": "",
        "taxaEntrega": 0,
        "valorParaTroco": None,
        "status": "Pendente",
        "motoristaId": None,
        "motoristaNome": None,
        "dataSaida": None,
        "dataEntrega": None,
        "dataPedido": agora.isoformat(),
        "observacoes": "Pedido feito pelo WhatsApp",
        "previsaoEntrega": None,
    }


def criar_pedido_whatsapp(jid, sessao, cfg, nome=""):
    """Grava o pedido fechado na tabela `pedidos`. Devolve o numero (PED-...) ou None.

    Nunca levanta excecao: sem banco, sem permissao de escrita ou sem
    BOT_EMPRESA_ID o bot volta ao comportamento antigo (so registra no log) e não
    promete numero de pedido ao cliente.
    """
    if not PEDIDOS_DSN or not CATALOGO_EMPRESA or not PEDIDOS_GRAVAR:
        return None
    try:
        import pg8000.native
    except ImportError:
        log("pg8000 ausente: pedido do WhatsApp nao sera gravado no banco")
        return None
    telefone = _so_digitos(str(jid or "").split("@")[0]) or None
    agora = datetime.datetime.now(datetime.timezone.utc)
    total = round(float(sessao.get("total") or 0), 2)
    itens = [_venda_item_json(sessao)]
    pagamentos = [_venda_pagamento_json(sessao.get("pagamento"), total)]
    entrega = _venda_delivery_json(sessao, agora)
    observacoes = "Pedido feito pelo WhatsApp"
    if entrega:
        observacoes += " - entrega: " + (sessao.get("endereco") or "")
    partes = _dsn_partes(PEDIDOS_DSN)
    extra = {}
    if partes["sslmode"] in ("require", "verify-ca", "verify-full"):
        import ssl

        extra["ssl_context"] = ssl.create_default_context()
    conn = None
    try:
        conn = pg8000.native.Connection(
            user=partes["user"],
            password=partes["password"],
            host=partes["host"],
            port=partes["port"],
            database=partes["database"],
            timeout=PEDIDOS_TIMEOUT,
            **extra,
        )
        conn.run("SET statement_timeout = '10s'")
        # Trava o contador enquanto gera o numero: dois pedidos ao mesmo tempo
        # (dois clientes, dois workers) nao podem sair com o mesmo PED-.
        # O pg8000.native autocommita cada comando, entao a trava e de SESSAO
        # (a de transacao terminaria no fim do SELECT e nao seguraria nada).
        conn.run("SELECT pg_advisory_lock(918273645)")
        cliente_id = None
        cliente_nome = (nome or "").strip() or None
        if telefone:
            achado = conn.run(
                "SELECT id, nome FROM clientes WHERE empresa_id = :empresa "
                "AND regexp_replace(coalesce(telefone, ''), '[^0-9]', '', 'g') "
                "LIKE :tel ORDER BY updated_at DESC NULLS LAST LIMIT 1",
                empresa=CATALOGO_EMPRESA,
                tel="%" + telefone[-8:],
            )
            if achado:
                cliente_id = str(achado[0][0] or "").strip() or None
                cliente_nome = str(achado[0][1] or "").strip() or cliente_nome
        linha = conn.run(
            "SELECT coalesce(max(nullif(regexp_replace(numero, '[^0-9]', '', "
            "'g'), '')::int), 0) FROM pedidos "
            "WHERE empresa_id = :empresa AND numero LIKE 'PED-%'",
            empresa=CATALOGO_EMPRESA,
        )
        numero = "PED-%04d" % (int(linha[0][0] or 0) + 1)
        conn.run(
            "INSERT INTO pedidos ("
            "id, empresa_id, numero, data_pedido, cliente_id, cliente_nome, "
            "cliente_telefone, cliente_endereco, itens, produtos, servicos, "
            "pagamentos, materiais_consumidos, delivery_info, total, status, "
            "operador, origem, observacoes, created_at, updated_at, recebido, "
            "sync, desconto_total, acrescimo_total"
            ") VALUES ("
            ":id, :empresa, :numero, :data_pedido, :cliente_id, :cliente_nome, "
            ":cliente_telefone, :cliente_endereco, cast(:itens as jsonb), "
            "cast(:itens as jsonb), cast(:servicos as jsonb), "
            "cast(:pagamentos as jsonb), cast(:materiais as jsonb), "
            "cast(:delivery as jsonb), :total, :status, :operador, :origem, "
            ":observacoes, :criado, :atualizado, false, false, 0, 0"
            ")",
            id=str(uuid.uuid4()),
            empresa=CATALOGO_EMPRESA,
            numero=numero,
            data_pedido=agora,
            cliente_id=cliente_id,
            cliente_nome=cliente_nome,
            cliente_telefone=telefone,
            cliente_endereco=sessao.get("endereco") or None,
            itens=json.dumps(itens, ensure_ascii=False),
            servicos=json.dumps([], ensure_ascii=False),
            pagamentos=json.dumps(pagamentos, ensure_ascii=False),
            materiais=json.dumps([], ensure_ascii=False),
            delivery=json.dumps(entrega, ensure_ascii=False) if entrega else None,
            total=total,
            status="Pendente",
            operador=BOT_OPERADOR,
            origem="WhatsApp",
            observacoes=observacoes,
            criado=agora,
            atualizado=agora,
        )
        # pg8000.native autocommita: o INSERT acima ja esta gravado.
        log(f"pedido {numero} gravado no banco ({jid})")
        return numero
    except Exception as e:
        log(f"nao consegui gravar o pedido de {jid}: {type(e).__name__}: {e}")
        return None
    finally:
        if conn:
            try:
                conn.run("SELECT pg_advisory_unlock(918273645)")
            except Exception:
                pass
            try:
                conn.close()
            except Exception:
                pass


def foco_config(cfg):
    """(assuntos do nicho, bloqueios, texto de fora do tema) de negocio.json -> "foco"."""
    foco = cfg.get("foco") or {}
    if not isinstance(foco, dict):
        foco = {}
    assuntos = [str(a).strip() for a in (foco.get("assuntos") or []) if str(a).strip()]
    bloqueios = {}
    for gatilho, resposta in (foco.get("bloqueios") or {}).items():
        if str(gatilho).strip() and str(resposta).strip():
            bloqueios[str(gatilho).strip()] = str(resposta).strip()
    fora = str(foco.get("fora_do_tema") or "").strip() or FORA_TEMA_TEXT
    return assuntos, bloqueios, fora


def nao_mencionar_config(cfg):
    """Palavras que a IA nunca pode afirmar (ex.: 'animal', 'catalogo').

    Vale so para o que o MODELO escreve: o cliente pode perguntar o que quiser.
    """
    foco = cfg.get("foco") or {}
    if not isinstance(foco, dict):
        return []
    return [str(t).strip() for t in (foco.get("nao_mencionar") or []) if str(t).strip()]


def _apresentacao(cfg):
    """Texto de "o que a loja faz", montado com os servicos cadastrados."""
    cfg = cfg if isinstance(cfg, dict) else {}
    servicos = _join(cfg.get("servicos") or []) or "os serviços da loja"
    texto = str(cfg.get("apresentacao") or "").strip() or APRESENTACAO_TEXT
    if "{servicos}" in texto:
        texto = texto.replace("{servicos}", servicos)
    if "{catalogo}" in texto:
        texto = texto.replace("{catalogo}", _catalogo_resumo(cfg))
    return texto


def _texto_fora(assuntos, fora):
    if "{assuntos}" in fora:
        fora = fora.replace("{assuntos}", _join(assuntos) if assuntos else "seu pedido")
    return fora


def _dados_oficiais(cfg):
    """Tudo o que a loja cadastrou, em texto, para o modelo nao ter o que inventar."""
    linhas = []
    horario = cfg.get("horario") or {}
    if isinstance(horario, dict) and str(horario.get("texto") or "").strip():
        linhas.append("Horario de atendimento: " + str(horario["texto"]).strip())
    if str(cfg.get("endereco") or "").strip():
        linhas.append("Endereco: " + str(cfg["endereco"]).strip())
    if _join(cfg.get("formas_pagamento") or []):
        linhas.append("Formas de pagamento: " + _join(cfg.get("formas_pagamento") or []))
    if _join(cfg.get("servicos") or []):
        linhas.append("Servicos: " + _join(cfg.get("servicos") or []))
    if str(cfg.get("entrega") or "").strip():
        linhas.append("Entrega: " + str(cfg["entrega"]).strip())
    if str(cfg.get("pedido") or "").strip():
        linhas.append("Pedidos: " + str(cfg["pedido"]).strip())
    assuntos, bloqueios, _fora = foco_config(cfg)
    if assuntos:
        linhas.append("Assuntos que a loja atende: " + _join(assuntos))
    if bloqueios:
        linhas.append(
            "Nao trabalhamos com: " + _join(list(bloqueios.keys())) + "."
        )
    return "\n".join(linhas)


# --- parametros do modelo ---
# Temperatura baixa + seed fixa = mesma pergunta tende a gerar a mesma resposta.
# O modelo fraco nao tem "criatividade util" aqui: ele so precisa redigir.
NUM_CTX = int(os.getenv("BOT_NUM_CTX", "3072"))
NUM_PREDICT = int(os.getenv("BOT_NUM_PREDICT", "90"))
# 0 = CPU (2 GB de VRAM nao comportam o 3B inteiro). -1 deixa o Ollama decidir.
NUM_GPU = int(os.getenv("BOT_NUM_GPU", "0"))
TEMPERATURE = float(os.getenv("BOT_TEMPERATURE", "0.1"))
TOP_P = float(os.getenv("BOT_TOP_P", "0.8"))
TOP_K = int(os.getenv("BOT_TOP_K", "20"))
REPEAT_PENALTY = float(os.getenv("BOT_REPEAT_PENALTY", "1.15"))
SEED = int(os.getenv("BOT_SEED", "42"))
KEEP_ALIVE = os.getenv("BOT_KEEP_ALIVE", "24h")
# Mantem o modelo carregado na memoria (o cold start leva 20-30 s).
WARMUP = os.getenv("BOT_WARMUP", "1").strip().lower() not in ("0", "nao", "não", "false")
WARMUP_INTERVAL = int(os.getenv("BOT_WARMUP_INTERVAL", "60"))


def _model_options():
    return {
        "temperature": TEMPERATURE,
        "top_p": TOP_P,
        "top_k": TOP_K,
        "repeat_penalty": REPEAT_PENALTY,
        "seed": SEED,
        "num_ctx": NUM_CTX,
        "num_predict": NUM_PREDICT,
        "num_gpu": NUM_GPU,
    }


def _contexto_catalogo(text):
    """Os produtos que a mensagem cita, com preco real, para o modelo so redigir."""
    itens = _catalogo_buscar(text, limite=8)
    if not itens:
        return ""
    linhas = []
    for it in itens:
        preco = _preco_texto(it)
        linha = "- " + it["nome"]
        if preco:
            linha += f": {preco}"
        if USAR_ESTOQUE and it["estoque"] <= 0:
            linha += " (em falta)"
        linhas.append(linha)
    return "\n".join(linhas)


def ask_model(jid, text):
    cfg = load_config()
    msgs = list(history[jid])
    prompt = load_prompt()
    if prompt:
        msgs.insert(0, {"role": "system", "content": prompt})
    dados = _dados_oficiais(cfg)
    if EXTRA_INFO:
        dados = (dados + "\n" + EXTRA_INFO).strip()
    if dados:
        msgs.insert(
            0,
            {
                "role": "system",
                "content": "Informacoes oficiais da loja. Fale so do que esta nesta lista, "
                "nunca invente produto, servico, preco, prazo ou horario, e nao ofereca nada "
                "que nao esteja aqui (se pedirem algo fora da lista, diga que vai confirmar "
                "com a equipe):\n" + dados,
            },
        )
    catalogo = _contexto_catalogo(text)
    if catalogo:
        msgs.insert(
            0,
            {
                "role": "system",
                "content": "Produtos do catalogo que combinam com a mensagem (dados reais do "
                "sistema; use no maximo dois e nao altere nome nem preco):\n" + catalogo,
            },
        )
    msgs.append({"role": "user", "content": text})
    payload = {
        "model": MODEL,
        "stream": False,
        "keep_alive": KEEP_ALIVE,
        "messages": msgs,
        "options": _model_options(),
    }
    started = time.time()
    out = http_json(f"{OLLAMA_URL}/api/chat", payload, timeout=240)
    answer = ((out or {}).get("message") or {}).get("content", "").strip()
    took = time.time() - started
    if answer:
        history[jid].append({"role": "user", "content": text})
        history[jid].append({"role": "assistant", "content": answer})
    return answer, took


def warmup_loop():
    """Mantem o modelo carregado e aquecido.

    Sem isso, a primeira mensagem depois de um tempo parado paga 20-30 s de
    carga do modelo. Um ping a cada BOT_WARMUP_INTERVAL segundos (padrao 60s)
    mantem o processo quente sem gastar CPU de verdade.
    """
    payload = {
        "model": MODEL,
        "prompt": "oi",
        "stream": False,
        "keep_alive": KEEP_ALIVE,
        "options": dict(_model_options(), num_predict=1),
    }
    while True:
        try:
            http_json(f"{OLLAMA_URL}/api/generate", payload, timeout=180)
            log("warmup ok: modelo carregado")
        except Exception as e:
            log(f"warmup falhou: {type(e).__name__}: {e}")
        time.sleep(max(60, WARMUP_INTERVAL))



def remember_sent(mid):
    """Guarda o id do que o bot enviou: esse id volta no webhook SEND_MESSAGE
    e nao pode ser confundido com uma resposta humana (senao o bot se pausa)."""
    if not mid:
        return
    if len(bot_sent) == bot_sent.maxlen:
        bot_sent_set.discard(bot_sent[0])
    bot_sent.append(mid)
    bot_sent_set.add(mid)


def send(jid, text):
    # Numero na lista de ignorados nao recebe nada: nem resposta, nem mensagem de
    # teste. A checagem fica aqui tambem para valer em qualquer chamador do bot.
    if _numero_ignorado(jid):
        log(f"nao enviei para {jid}: numero em BOT_IGNORAR_NUMEROS")
        return None
    # Teto global de envios por minuto. Sem ele, conversa em loop (um ou varios
    # contatos) mandava mensagem sem parar e derrubava o bot/container.
    if not _reservar_envio_global():
        log(
            f"nao enviei para {jid}: teto de {MAX_ENVIOS_MINUTO} envios/min "
            "atingido — pausando o bot"
        )
        set_global_pause(PAUSA_LOOP_MIN)
        return None
    resp = http_json(
        f"{EVOLUTION_URL}/message/sendText/{INSTANCE}",
        {"number": jid.split("@")[0], "text": text},
        timeout=60,
    )
    if isinstance(resp, dict):
        remember_sent((resp.get("key") or {}).get("id"))
        with _loop_lock:
            _ultimas_respostas[jid].append(time.time())
    return resp


def compose_reply(jid, text, nome=""):
    """Decide a resposta sem enviar nada. Devolve (texto, origem, detalhe).

    Ordem das regras (da mais certeira para a mais aberta):
    bloqueio -> pedido -> catalogo -> dados oficiais -> preco -> modelo.
    Origem: config (dado do negocio.json), bloqueio (assunto que a loja nao trabalha),
    pedido, catalogo, catalogo_vazio, saudacao, fora_tema, fallback_preco,
    fallback_valor, fallback_fato, modelo, vazio ou erro_ollama.
    """
    config = load_config()
    assuntos, bloqueios, fora_texto = foco_config(config)
    # Assunto que a loja nao trabalha (ex.: "venda de animais") tem resposta pronta: nem
    # preco nem IA passam por cima disso.
    for gatilho, resposta in bloqueios.items():
        if _casa_termo(gatilho, text):
            return _fill(resposta), "bloqueio", gatilho
    # Venda do inicio ao fim: compra em andamento (quantidade -> entrega ->
    # pagamento) e o "sim" que confirma o que foi oferecido. Sem isso o cliente
    # aprovava o produto e caia em "fora do tema" — a venda morria ali.
    resposta_venda = _venda_continuar(jid, text, config, nome=nome)
    if resposta_venda:
        return resposta_venda
    # Intencao de compra nao pode cair na consulta de status ("quero fazer um pedido").
    if PEDIDO_FAZER_RE.search(text) and not re.search(
        r"(?i)(meu|meus|status|onde|quando|chegou|chega|rastre|andamento|pago|entregue)",
        text,
    ):
        # "fazer o pedido" logo depois de uma oferta e a compra DESSE item: sem
        # isso o cliente ouvia "me passa o numero do pedido" (consulta de status)
        # ou "me diz qual item" e a venda recomecava do zero.
        item = _venda_escolher(jid, text) or _venda_item_da_resposta(jid)
        if item:
            resposta = _venda_abrir(jid, item, config, nome=nome)
            if resposta:
                return resposta, "venda", "pedido novo: compra iniciada"
        novo = str(config.get("pedido_novo") or "").strip() or CATALOGO_TEXTO
        return _fill(novo), "pedido", "novo pedido"
    # Pedido vem ANTES do filtro de preco: "quanto ficou meu pedido?" tem resposta real.
    # Tanto pergunta de status quanto pedido de confirmacao passam por aqui: sem numero o
    # bot pergunta o numero do pedido para conseguir conferir/confirmar.
    if PEDIDO_RE.search(text) or PEDIDO_CONFIRMAR_RE.search(text):
        pedidos = consultar_pedidos(jid, text)
        if pedidos:
            return _fill(_formata_pedidos(pedidos)), "pedido", f"{len(pedidos)} pedido(s)"
        citado = re.search(r"(?i)\bped[-\s]?(\d{1,6})\b", text or "")
        if citado:
            # O cliente citou um numero e a busca nao achou: pede pra conferir o numero.
            return _fill(str(config.get("pedido") or "").strip() or PEDIDO_TEXT), "pedido", "pedido nao encontrado"
        # Pedido/status/confirmacao sem numero: pergunta o numero do pedido para confirmar.
        return _fill(PEDIDO_ASK), "pedido", "pedidos: pedir numero"
    # Escolha de produto na lista que o bot acabou de mostrar: tem prioridade sobre
    # uma nova busca no catalogo (que reabria a lista inteira e a venda morria).
    # Pergunta de preco segue para o fallback de preco (nao abre venda).
    if not MONEY_RE.search(text):
        escolhido, parecidos = _venda_nome_na_lista(jid, text)
        if escolhido:
            resposta = _venda_abrir(jid, escolhido, config, nome=nome)
            if resposta:
                return resposta, "venda", f"escolha na lista: {escolhido['nome']}"
            return _venda_sem_estoque(config, escolhido)
        if parecidos:
            _oferta_lembrar(jid, parecidos)
            return (
                _fill(_formata_catalogo(parecidos, text)),
                "catalogo",
                f"{len(parecidos)} item(ns) da lista",
            )
    # --- catalogo: o que a loja tem de verdade (nome, preco e estoque do sistema) ---
    # "e de 20 kilos?" aproveita a marca dita na mensagem anterior.
    busca = _catalogo_com_contexto(jid, text)
    ordem_preco = None
    if PRECO_RE.search(busca):
        # "mais barata" x "mais cara": o preco ordena a lista.
        ordem_preco = "desc" if re.search(r"(?i)mais\s+car[oa]s?", busca) else "asc"
    # Comparacao entre marcas ("diferenca entre special dog e golden"): o modelo de
    # 3B inventava vantagem de marca. Quem compara e a equipe.
    if COMPARA_RE.search(busca):
        return _fill(FALLBACK), "fallback_fato", "comparacao entre produtos"
    # "tem promocao hoje?": desconto real do cadastro, nao o produto que tem
    # "Promocao" no nome (cartazete, brinquedo).
    if CATALOGO_DSN and PROMO_RE.search(busca):
        promo = _catalogo_promocoes(busca)
        if promo:
            _oferta_lembrar(jid, promo)
            return (
                _fill(_formata_catalogo(promo)),
                "catalogo",
                f"{len(promo)} promoção(ões)",
            )
        # Sem desconto ativo no cadastro: diz isso em vez de cair em "fora do tema".
        return (
            _fill(
                "Nenhum produto está com promoção ativa agora: o preço que eu passo "
                "já é o preço de hoje."
            ),
            "catalogo",
            "sem promocao",
        )
    if CATALOGO_DSN and _catalogo_quer_ver(text):
        resumo = _catalogo_resumo(config)
        return _fill(resumo or CATALOGO_TEXTO), "catalogo", "resumo"
    # Preco de servico (banho, tosa, vacina, taxi dog): sem valor em
    # "servicos_detalhes" o bot NAO chuta nem cai no catalogo (responderia o preco
    # de um shampoo para quem perguntou do banho).
    if config and MONEY_RE.search(text) and SERVICO_RE.search(text):
        detalhes = [
            str(d).strip() for d in (config.get("servicos_detalhes") or []) if str(d).strip()
        ]
        if not detalhes:
            return _fill(FALLBACK), "fallback_preco", "servico sem preco"
    if config:
        resposta, gatilho = fact_reply(config, text)
        if resposta:
            return _fill(resposta), "config", gatilho
    # Alimentacao / dose ("quanto de racao devo dar"): e conselho da equipe,
    # nunca busca de preço nem palpite do modelo. Deve vir ANTES do catalogo,
    # pq "ração" aciona ITEM_NOME_RE mas a intencao e orientacao, nao compra.
    # Pergunta de preco nunca cai em conselho de alimentacao ("quanto custa a racao"
    # e consulta de preco, nao dose).
    if NUTRICAO_RE.search(text) and not MONEY_RE.search(text):
        texto_conselho = str(config.get("conselho") or "").strip() or CONSELHO_TEXT
        return _fill(texto_conselho), "conselho", None
    if CATALOGO_DSN and (
        _catalogo_quer_item(busca)
        or PROBLEMA_RE.search(busca)
        or (_pesos_texto(busca) and _catalogo_quer_lista(busca))
    ) and _catalogo_termos(busca):
        # "meu gato esta com pulga": busca pelo problema, nao pela especie.
        problema = bool(PROBLEMA_RE.search(busca)) and not _catalogo_quer_item(busca)
        _lembrar_busca(jid, busca)
        itens = _catalogo_buscar(
            busca,
            limite=_limite_catalogo(busca),
            sem_animais=problema,
            ordem_preco=ordem_preco,
        )
        if itens and _catalogo_tem_item_do_assunto(busca, itens):
            pergunta = _pergunta_pet(busca, itens, config)
            if pergunta:
                return _fill(pergunta), "catalogo", "qual pet"
            # O que foi oferecido vira a compra se o cliente responder "sim".
            _oferta_lembrar(jid, itens)
            return (
                _fill(_formata_catalogo(itens, busca, sem_animais=problema)),
                "catalogo",
                f"{len(itens)} item(ns)",
            )
        itens = _catalogo_categoria(busca)
        if itens:
            _oferta_lembrar(jid, itens)
            return _fill(_formata_catalogo(itens)), "catalogo", "categoria"
        if not _tem_substantivo_produto(text):
            return _fill(FALLBACK), "fallback_fato", "nao e produto"
        return _fill(CATALOGO_VAZIO), "catalogo_vazio", None
    # Substantivo de produto puro sem verbo de compra ("coleira para gato",
    # "raca golden cachorro"): tenta o catalogo antes de chamar o modelo.
    if CATALOGO_DSN and ITEM_NOME_RE.search(busca) and _catalogo_termos(busca):
        _lembrar_busca(jid, busca)
        pesos = _pesos_texto(busca)
        itens = _catalogo_buscar(
            busca, limite=_limite_catalogo(busca), ordem_preco=ordem_preco
        )
        if not itens or not _catalogo_tem_item_do_assunto(busca, itens):
            # Busca mais solta: so o primeiro substantivo (ex. "coleira"),
            # sem exigir que todos os termos casem — mas o tamanho pedido vale.
            itens = _catalogo_buscar(
                _catalogo_termos(busca)[0],
                limite=_limite_catalogo(busca),
                pesos=pesos,
                ordem_preco=ordem_preco,
            )
        if itens and _catalogo_tem_item_do_assunto(busca, itens):
            pergunta = _pergunta_pet(busca, itens, config)
            if pergunta:
                return _fill(pergunta), "catalogo", "qual pet"
            _oferta_lembrar(jid, itens)
            return (
                _fill(_formata_catalogo(itens, busca)),
                "catalogo",
                f"{len(itens)} item(ns)",
            )
        itens = _catalogo_categoria(busca)
        if itens:
            _oferta_lembrar(jid, itens)
            return _fill(_formata_catalogo(itens)), "catalogo", "categoria"
        if not _tem_substantivo_produto(text):
            return _fill(FALLBACK), "fallback_fato", "nao e produto"
        return _fill(CATALOGO_VAZIO), "catalogo_vazio", None
    if config and MONEY_RE.search(text):
        return _fill(FALLBACK), "fallback_preco", None
    # Saude do pet: nunca deixa o modelo improvisar conduta ou remedio.
    if SAUDE_RE.search(text):
        texto_saude = str(config.get("saude") or "").strip() or SAUDE_TEXT
        return _fill(texto_saude), "saude", None
    # Alimentacao (dose, frequencia, "pode comer todo dia"): tambem e equipe.
    if NUTRICAO_RE.search(text) and not MONEY_RE.search(text):
        texto_conselho = str(config.get("conselho") or "").strip() or CONSELHO_TEXT
        return _fill(texto_conselho), "conselho", None
    # Cuidados gerais do pet: nao deixa o modelo improvisar.
    if CUIDADO_RE.search(text):
        texto_cuidado = str(config.get("cuidado") or "").strip() or CUIDADO_TEXT
        return _fill(texto_cuidado), "cuidado", None
    # Tema da loja sem dado cadastrado (ex.: "formas_pagamento" vazio): responde
    # "vou confirmar com a equipe" em vez de deixar a IA preencher o buraco.
    if TEMAS_ABERTOS_RE.search(text):
        return _fill(FALLBACK), "fallback_fato", "tema sem cadastro"
    # Cortesia curta ("bom dia", "obrigado"): resposta fixa, o modelo nao acrescenta nada.
    if len(text) <= 60 and SAUDACAO_RE.search(text):
        saudacao_cfg = str(config.get("saudacao") or "").strip()
        norma = _norm(text)
        dia = None
        if "bom dia" in norma:
            dia = "Bom dia"
        elif "boa tarde" in norma:
            dia = "Boa tarde"
        elif "boa noite" in norma:
            dia = "Boa noite"
        if saudacao_cfg:
            if dia:
                # Troca o "Oi!" inicial pela saudacao do dia, sem perder o resto.
                saudacao_cfg = re.sub(
                    r"^oi!?\s*", dia + "! ", saudacao_cfg, count=1, flags=re.I
                )
            return _fill(saudacao_cfg), "saudacao", None
        if dia:
            return _fill(dia + "! Como posso ajudar?"), "saudacao", None
        return _fill(SAUDACAO_TEXT), "saudacao", None
    if len(text) <= 60 and AGRADECIMENTO_RE.search(text):
        return (
            _fill(str(config.get("agradecimento") or "").strip() or AGRADECIMENTO_TEXT),
            "saudacao",
            "agradecimento",
        )
    # "o que voce pode fazer?" e apresentacao: lista o que a loja faz, em vez de
    # mandar o cliente para a equipe.
    if AJUDA_RE.search(text):
        return _fill(_apresentacao(config)), "config", "apresentacao"
    # O cliente reclamou que a resposta se repetiu: responde diferente e pede detalhe.
    if REPETICAO_RE.search(text):
        return (
            _fill(str(config.get("repeticao") or "").strip() or REPETICAO_TEXT),
            "config",
            "repeticao",
        )
    # Elogio/conversa curta: resposta propria (antes repetia o texto de fora do tema).
    if len(text) <= 40 and CORTESIA_RE.search(text):
        return (
            _fill(str(config.get("cortesia") or "").strip() or CORTESIA_TEXT),
            "saudacao",
            "cortesia",
        )
    # Fora do escopo da loja: nao chama o modelo. E aqui que ele inventava produto e
    # servico que a loja nao tem. Mensagem que cita um pet continua valendo.
    if STRICT or (
        assuntos
        and not any(_casa_assunto(a, text) for a in assuntos)
        and not PET_RE.search(text)
    ):
        return _fill(_texto_fora(assuntos, fora_texto)), "fora_tema", None
    try:
        answer, _took = ask_model(jid, text)
    except urllib.error.HTTPError as e:
        return "", "erro_ollama", f"HTTP {e.code}"
    except Exception as e:
        return "", "erro_ollama", type(e).__name__
    if not answer:
        return "", "vazio", None
    if MONEY_RE.search(answer) or _valores(answer):
        # Preco so passa se for EXATAMENTE um valor do catalogo enviado ao modelo
        # (e todo numero da resposta precisa estar nele: "R$ 60" tambem conta).
        permitidos = _valores(_contexto_catalogo(text))
        citados = _valores(answer)
        if not citados or not citados <= permitidos:
            return _fill(FALLBACK), "fallback_valor", None
    if META_RE.search(answer):
        return _fill(FALLBACK), "fallback_fato", "ia falou de sistema/acesso"
    # A IA inventou produto/servico que nao existe (foi assim que ela "vendeu" animais):
    # qualquer resposta que cite assunto bloqueado ou palavra proibida vira fallback.
    proibidos = [g for g in bloqueios if _casa_termo(g, answer)]
    proibidos += [t for t in nao_mencionar_config(config) if _casa_termo(t, answer)]
    if proibidos:
        return _fill(FALLBACK), "fallback_fato", f"ia citou {proibidos[0]}"
    if FACT_RE.search(answer) and (config or not EXTRA_INFO):
        return _fill(FALLBACK), "fallback_fato", None
    # A resposta da IA ofereceu um produto especifico: guarda esse item para o
    # "sim" do cliente virar pedido em vez de cair em fora do tema.
    _oferta_destacar(jid, answer)
    return answer, "modelo", None


def handle(jid, text, name):
    if is_globally_paused():
        log(f"bot pausado (global) — nao respondi {jid}")
        return
    if is_muted(jid):
        log(f"{jid} esta em pausa — nao respondi")
        return
    # Loop com outro bot: para ANTES de gerar resposta e pausa o contato.
    # Sem isso a conversa seguia sem fim (o bot caiu respondendo a outro bot).
    if _loop_estourou(jid, text):
        log(f"loop detectado com {jid}: nao respondi e pausei o contato")
        mute_for(jid, LOOP_MUTE_MIN, "possivel bot do outro lado (loop)")
        return
    if not in_active_hours():
        log(f"fora da janela {ACTIVE_HOURS} — nao respondi {jid}")
        return
    if KEYWORDS and not any(k in text.lower() for k in KEYWORDS):
        log(f"sem palavra-chave — nao respondi {jid}")
        return
    if handoff_hit(text):
        record_question(jid, name, text, _fill(HANDOFF_TEXT), "handoff", "pedido de atendente")
        try:
            send(jid, _fill(HANDOFF_TEXT))
            log(f"transferido para humano {jid} ({name or 'sem nome'})")
        except Exception as e:
            log(f"falha ao transferir {jid}: {type(e).__name__}: {e}")
        mute_for(jid, HANDOFF_MUTE_MIN, "pedido de atendente")
        return
    if not within_rate(jid):
        log(f"rate-limit {jid} (>{MAX_REPLIES_HOUR}/h) — nao respondi")
        return
    answer, origem, detalhe = compose_reply(jid, text, nome=name or "")
    record_question(jid, name, text, answer, origem, detalhe)
    if not answer:
        log(f"sem resposta para {jid} ({origem} {detalhe or ''})")
        return
    # Resposta identica a anterior nao sai de novo: e o padrao de conversa em
    # loop (o outro bot responde igual e a conversa nunca termina).
    if _texto_norm(answer) == _texto_norm(_ultima_resposta_texto(jid)):
        log(f"resposta igual a anterior para {jid} — nao enviei")
        return
    # Guarda o que o cliente acabou de ler: o proximo "sim" aponta para este texto.
    _lembrar_resposta(jid, answer)
    if INTRO and time.time() - last_intro.get(jid, 0) > 12 * 3600:
        answer = f"{_fill(INTRO)}\n\n{answer}"
        last_intro[jid] = time.time()
    try:
        if send(jid, answer) is None:
            return
        replies[jid].append(time.time())
        marca = origem + (f"/{detalhe[:18]}" if detalhe else "")
        log(f"respondido {jid} ({name or 'sem nome'}) em [{marca}] | {len(answer)} chars")
    except urllib.error.HTTPError as e:
        log(f"sendText HTTP {e.code} para {jid}: {e.read()[:200]}")
    except Exception as e:
        log(f"sendText erro para {jid}: {type(e).__name__}: {e}")


def worker():
    while True:
        time.sleep(1)
        now = time.time()
        due = []
        with pending_lock:
            for jid in [j for j, v in pending.items() if now - v["at"] >= DEBOUNCE]:
                due.append((jid, pending.pop(jid)))
        for jid, item in due:
            try:
                handle(jid, item["text"], item["name"])
            except Exception as e:
                log(f"falha ao tratar {jid}: {type(e).__name__}: {e}")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    protocol_version = "HTTP/1.1"

    def _reply(self, code, body=b'{"ok":true}'):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        # A versao web do app chama estas rotas de outra origem.
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, x-bot-token")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self._reply(204, b"")

    def do_GET(self):
        rota, _, consulta = self.path.partition("?")
        if rota == "/admin/perguntas":
            if not self._autorizado():
                return self._reply(401, b'{"error":"token invalido"}')
            params = {}
            for parte in consulta.split("&"):
                if "=" in parte:
                    chave, valor = parte.split("=", 1)
                    params[chave] = valor
            try:
                limite = int(params.get("limit") or 50)
            except ValueError:
                limite = 50
            limite = max(1, min(limite, 500))
            somente_falhas = (params.get("only") or "falhas") != "todas"
            entradas, contagem, total = load_questions(limite, somente_falhas)
            return self._reply(
                200,
                json.dumps(
                    {
                        "ok": True,
                        "filtro": "falhas" if somente_falhas else "todas",
                        "total_gravadas": total,
                        "counts": contagem,
                        "entradas": entradas,
                    },
                    ensure_ascii=False,
                ).encode("utf-8"),
            )
        if rota in ("/", "/health", "/webhook"):
            info = {
                "ok": True,
                "model": MODEL,
                "instance": INSTANCE,
                "active_hours": ACTIVE_HOURS or "24h",
                "mute_human_min": HUMAN_MUTE_MIN,
                "empresa": EMPRESA_NOME,
                "config_file": CONFIG_FILE,
                "config_facts": len(fact_answers(load_config())),
                "strict": STRICT,
                "foco_assuntos": len(foco_config(load_config())[0]),
                "foco_bloqueios": len(foco_config(load_config())[1]),
                "pedidos_consulta": bool(PEDIDOS_DSN),
                "catalogo_consulta": bool(CATALOGO_DSN),
                "catalogo_empresa": CATALOGO_EMPRESA or "(todas)",
                "catalogo_itens": len(_catalogo["itens"]),
                "catalogo_grupos": len(_catalogo["grupos"]),
                "catalogo_erro": _catalogo["erro"],
                "modelo_options": _model_options(),
                "warmup": WARMUP,
                "foco_nao_mencionar": len(nao_mencionar_config(load_config())),
                "prompt_source": "file" if PROMPT_FILE else ("env" if PROMPT_INLINE else "default"),
                "prompt_chars": len(load_prompt()),
                "keywords": KEYWORDS,
                "paused": is_globally_paused(),
                "paused_until": (None if paused_until_global == float("inf") else round(paused_until_global, 3)),
                "paused_contacts": len(muted_until),
                "state_file": STATE_FILE,
            }
            self._reply(200, json.dumps(info).encode())
        else:
            self._reply(404, b'{"ok":false}')

    def _json_body(self, raw):
        try:
            return json.loads(raw.decode("utf-8", "replace")) if raw.strip() else {}
        except json.JSONDecodeError:
            return {}

    def _autorizado(self):
        if not ADMIN_TOKEN:
            return True
        return (self.headers.get("x-bot-token") or "").strip() == ADMIN_TOKEN

    def do_POST(self):
        path = self.path.rstrip("/")
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        body = self._json_body(raw)

        # --- rotas de administracao / teste pelo app ---
        if path in ("/chat", "/admin/pause", "/admin/resume"):
            if not self._autorizado():
                return self._reply(401, b'{"error":"token invalido"}')
            if path == "/admin/pause":
                try:
                    minutos = int(body.get("minutes") or 0)
                except (TypeError, ValueError):
                    minutos = 0
                set_global_pause(minutos)
                return self._reply(
                    200,
                    json.dumps({"paused": True, "minutes": minutos}).encode(),
                )
            if path == "/admin/resume":
                resume_bot()
                return self._reply(200, b'{"paused": false}')
            texto = str(body.get("text") or "").strip()[:MAX_INPUT]
            nome_teste = str(body.get("nome") or "").strip()[:80]
            if not texto:
                return self._reply(400, b'{"error":"texto vazio"}')
            # Teste simulando um cliente: manda o telefone e a consulta de pedido roda de verdade.
            telefone = re.sub(r"\D", "", str(body.get("telefone") or ""))
            jid_teste = f"{telefone}@s.whatsapp.net" if len(telefone) >= 10 else "__app__"
            inicio = time.time()
            try:
                resposta, origem, detalhe = compose_reply(jid_teste, texto, nome=nome_teste)
            except Exception as e:
                log(f"ERRO /chat: {type(e).__name__}: {e}")
                return self._reply(
                    500,
                    json.dumps({"error": f"{type(e).__name__}: {e}"}).encode(),
                )
            # Mesma memoria do WhatsApp: o teste pelo app tambem tem que aceitar
            # o "desejo adquirir" logo depois da oferta.
            try:
                _lembrar_resposta(jid_teste, resposta)
            except Exception as e:
                log(f"ERRO _lembrar_resposta: {type(e).__name__}: {e}")
            ms = int((time.time() - inicio) * 1000)
            log(f"teste pelo app [{origem}] {texto[:60]}")
            return self._reply(
                200,
                json.dumps(
                    {
                        "reply": resposta,
                        "source": origem,
                        "rule": detalhe,
                        "ms": ms,
                        "paused": is_globally_paused(),
                    }
                ).encode(),
            )

        if path not in ("/webhook", ""):
            return self._reply(404, b'{"ok":false}')
        self._reply(200)  # Evolution nao espera processamento
        inst = (body.get("instance") or "").strip()
        if inst and inst != INSTANCE:
            return  # webhook de outra empresa: este bot so atende a sua instancia
        event = (body.get("event") or "").lower().replace(".", "_")
        data = body.get("data") or {}
        key = data.get("key") or {}
        jid = key.get("remoteJid") or ""
        if not jid.endswith("@s.whatsapp.net"):
            return
        # Numero marcado para ignorar: nao responde e nem entra na fila.
        if _numero_ignorado(jid):
            log(f"ignorado de {jid}: numero em BOT_IGNORAR_NUMEROS")
            return
        # Loja respondeu pelo celular/app -> pausa o bot para esse contato (takeover).
        # So pausa quem o bot JA tinha atendido: operador/loja iniciando conversa pelo
        # Whats sem a conversa existir (ex.: o proprio dono testando o bot) nao pode
        # silenciar o atendente — e isso que vinha fazendo o bot "sumir" no Whats.
        if key.get("fromMe") or "send_message" in event:
            if key.get("id") in bot_sent_set:
                return  # foi o proprio bot: nao pausa nada
            if replies.get(jid):
                mute_for(jid, HUMAN_MUTE_MIN, "loja respondeu manualmente")
                return
            # Sem resposta anterior do bot nesta conversa: era o dono/operador falando com
            # o atendente — segue o fluxo normal abaixo.
        if "messages_upsert" not in event:
            return
        mid = key.get("id")
        if not mid:
            return
        # Corte por idade: mensagem antiga reenviada pela Evolution (historico que ela
        # reemite ao reconectar) nao e conversa nova — nao pode ser respondida de novo.
        idade = _ts_segundos(data)
        if idade is not None and MAX_IDADE_MIN > 0:
            atraso_min = (time.time() - idade) / 60
            if atraso_min > MAX_IDADE_MIN:
                log(
                    f"ignorado de {jid}: mensagem de {int(atraso_min)} min atras "
                    "(historico reenviado / ja respondida)"
                )
                return
        if not mark_seen(mid):
            return
        text = (extract_text(data) or "").strip()
        if not text:
            log(f"sem texto de {jid} — ignorado (audio/imagem)")
            return
        if len(text) > MAX_INPUT:
            text = text[:MAX_INPUT]
        name = (data.get("pushName") or "").strip()
        with pending_lock:
            pending[jid] = {"text": text, "name": name, "at": time.time()}
        log(f"recebido de {jid} ({name or 'sem nome'}): {text[:80]}")

    def log_message(self, fmt, *args):
        return


if __name__ == "__main__":
    if not INSTANCE:
        log("ERRO: defina BOT_INSTANCE no .env (nome da instancia na Evolution)")
        sys.exit(1)
    log(
        f"bot iniciado | empresa={EMPRESA_NOME} modelo={MODEL} instancia={INSTANCE} "
        f"ollama={OLLAMA_URL} "
        f"janela={ACTIVE_HOURS or '24h'} pausa_humano={HUMAN_MUTE_MIN}min "
        f"palavras_chave={KEYWORDS or 'todas'} estado={STATE_FILE} "
        f"ignorados={len(NUMEROS_IGNORADOS)} "
        f"catalogo={'sim' if CATALOGO_DSN else 'nao'} pedidos={'sim' if PEDIDOS_DSN else 'nao'}"
    )
    load_state()
    _seen_carregar()
    if CATALOGO_DSN:
        threading.Thread(target=_catalogo_carregar, kwargs={"forcar": True}, daemon=True).start()
    if WARMUP:
        threading.Thread(target=warmup_loop, daemon=True).start()
    threading.Thread(target=worker, daemon=True).start()
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
