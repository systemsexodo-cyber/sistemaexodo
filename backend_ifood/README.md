# Backend iFood — Sistema Êxodo

Serviço dedicado que conecta o **Sistema Êxodo** à **Merchant API de Pedidos do
iFood**. Ele fala com o iFood, normaliza os pedidos e entrega tudo pronto para o
app, que continua sendo a fonte da verdade do banco local.

> **Status:** Fase 1 (recebimento e ciclo de vida de pedidos) implementada e
> coberta por testes. Catálogo, logística e financeiro ficam para as próximas
> fases.

---

## 1. O que este serviço faz

| Faz | Não faz (ainda) |
| --- | --- |
| Autentica no iFood (OAuth `client_credentials`) | Sincronizar cardápio/preços |
| Recebe pedidos por **polling** e por **webhook** | Rastrear entregador (Logística) |
| Confirma, marca como pronto, despacha e cancela | Conciliação financeira / repasses |
| Normaliza itens, endereço, pagamentos e totais | Emitir NFC-e (isso é do app/bridge) |
| Guarda o payload bruto para auditoria | |
| Modo **mock** para testar sem credenciais | |

### Arquitetura

```
┌──────────────┐     HTTPS      ┌──────────────────┐     HTTPS      ┌──────────┐
│ App Êxodo    │ ─────────────► │ backend_ifood    │ ─────────────► │  iFood   │
│ (Flutter)    │ ◄───────────── │ (FastAPI+SQLite) │ ◄───────────── │ Merchant │
└──────────────┘   x-api-key    └──────────────────┘   OAuth/poll   └──────────┘
                                        ▲
                                        │ webhook (opcional)
                                        │
                                   Portal iFood
```

- O app **não** fala com o iFood diretamente.
- O backend mantém um cache dos pedidos; se o app estiver fechado, nada se perde.
- A importação para o banco local continua sendo feita pelo app (pelo
  `DataService`), preservando a sincronização local/Neon que já existe.

---

## 2. Início rápido (modo mock, sem credenciais)

> O modo mock serve para testar sem internet/credenciais. Para usar a **loja de
> teste real do iFood** (criada automaticamente no cadastro do Portal do
> Desenvolvedor e sem exigir CNPJ/CNAE), veja a seção 3.

```powershell
cd backend_ifood

python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt

Copy-Item .env.example .env
# No .env, deixe IFOOD_MOCK=true

python run.py
```

Abra <http://localhost:8107/docs>.

Em outro terminal, dispare um pedido de demonstração:

```powershell
curl -X POST http://localhost:8107/api/ifood/sincronizar `
  -H "x-api-key: troque-esta-chave" `
  -H "Content-Type: application/json" `
  -d "{}"
```

E liste:

```powershell
curl http://localhost:8107/api/ifood/pedidos -H "x-api-key: troque-esta-chave"
```

O pedido já nasce **confirmado** (= `IFOOD_AUTO_CONFIRM=true`).

### Conectando a tela iFood do app Flutter

O aplicativo já tem a tela **iFood** no menu da Home. Ela fala apenas com este
backend: as credenciais do iFood ficam no servidor, nunca no celular/desktop.

1. Com o backend rodando, abra **iFood** no menu do Sistema Êxodo.
2. Toque no ícone de engrenagem e informe:
   - **URL do backend**: `http://127.0.0.1:8107` no modo mock (ou o endereço
     público do backend em produção);
   - **x-api-key**: o valor de `IFOOD_API_KEY` do `.env` (`dev-key` no mock);
   - **empresa_id no backend** (opcional): normalmente deixe vazio. Preencha
     apenas se o backend atende mais de uma loja e você quer fixar uma
     integração.
3. A tela mostra se o backend está online, se está em mock, os pedidos por
   situação e as ações **Confirmar**, **Pronto**, **Despachar**, **Cancelar** e
   **Importar**.
4. **Importar** converte o pedido para `Pedido`/`ItemPedido`/`DeliveryInfo` e
   grava na Central de Pedidos. A importação é idempotente (o mesmo `order_id`
   sempre gera o mesmo `Pedido.id`), então clicar duas vezes não duplica.
5. Ao confirmar/pronto/despachar/cancelar, o status do pedido local já
   importado também é atualizado.

A configuração fica salva por empresa no `SharedPreferences` do app.

---

## 3. Passo a passo: loja de teste no iFood (sem CNPJ)

A documentação oficial confirma: **ao criar uma conta no Portal do
Desenvolvedor, o iFood cria automaticamente uma loja de teste e um aplicativo de
teste com credenciais**. Para essa etapa não é preciso ter loja no Portal do
Parceiro nem CNAE compatível. O CNAE só entra depois, para liberar a loja real
de produção.

Referências oficiais:

- Criar uma conta: <https://developer.ifood.com.br/pt-BR/docs/getting-started/first-steps/create-account>
- Criar um aplicativo: <https://developer.ifood.com.br/pt-BR/docs/getting-started/first-steps/create-app>
- Gerar pedido de teste: <https://developer.ifood.com.br/pt-BR/docs/getting-started/first-steps/generate-test-order>
- Fluxo de integração: <https://developer.ifood.com.br/pt-BR/docs/getting-started/first-steps/integration-flow>

### 3.1 Criar a conta e pegar as credenciais

1. Crie a conta em <https://developer.ifood.com.br/pt-BR/sign-up>. Use um e-mail
   que **não** esteja associado a uma conta existente do Portal do Parceiro.
2. Entre no portal e abra **Meus Apps**. Selecione o aplicativo de teste criado
   automaticamente e copie **client_id** e **client_secret**.
3. Preencha o `.env` (o `merchantId` pode ficar vazio por enquanto):

   ```env
   IFOOD_ENV=sandbox
   IFOOD_MOCK=false
   IFOOD_CLIENT_ID=...
   IFOOD_CLIENT_SECRET=...
   IFOOD_MERCHANT_ID=
   IFOOD_EMPRESA_ID=<id da empresa no Sistema Êxodo>
   ```

4. Suba o backend e teste o token:

   ```powershell
   curl -X POST http://localhost:8107/api/ifood/integracoes/testar `
     -H "x-admin-key: troque-esta-chave-admin" `
     -H "Content-Type: application/json" -d "{}"
   ```

   Um `"ok": true` significa que o token foi emitido.

5. Descubra o `merchantId` da loja de teste:

   ```powershell
   curl http://localhost:8107/api/ifood/integracoes/merchants `
     -H "x-admin-key: troque-esta-chave-admin"
   ```

   Copie o `id` retornado, preencha `IFOOD_MERCHANT_ID` e reinicie o backend.
   Se preferir, o mesmo dado aparece na área da loja/app do Portal do
   Desenvolvedor (API oficial: `GET /merchant/v1.0/merchants`).

> **Host:** o teste usa a mesma Merchant API da produção
> (`https://merchant-api.ifood.com.br`). O que muda são as credenciais e os dados
> da loja de teste. Não existe host separado de sandbox na documentação atual.

### 3.2 Gerar um pedido de teste

**Restaurante (Food):** no Portal do Desenvolvedor, abra **Testes > Gerar pedido
de teste**, selecione a loja de teste e confirme. O pedido é criado na hora.

**Petshop, Mercado, Farmácia e Shopping (multicategoria):** a geração automática
está temporariamente indisponível. Use a geração manual:

1. No portal, abra **Testes > Usuário de Testes** e copie o e-mail de teste.
2. Entre no app/site iFood com esse e-mail.
3. Configure o endereço de teste: pesquise **Ramal Bujari, 100**, confirme no
   mapa e informe o bairro **Bujari**.
4. Mantenha o backend rodando: ele faz polling a cada 30 s e é isso que mantém a
   loja de teste aberta.
5. Busque o nome exato da loja de teste. Se ela não aparecer, ative **Perfil >
   Editar Dados > Modo Teste**.
6. Monte o pedido e finalize com **dinheiro** ou **cartão na entrega**. PIX e
   débito em conta não estão disponíveis para teste.
7. Para cartão online, use somente os dados de teste:
   `4111 1111 1111 1111`, validade `03/2030`, CVV `737`.
8. Cupons de teste: `VOUCHER_IFOOD`, `VOUCHER_REST`, `VOUCHER_ENTGRATIS`.

Depois disso o backend recebe o evento, busca o pedido e ele aparece na tela
**iFood** do app.

### 3.3 Quando o CNAE importa

O CNAE é exigência da **loja real de produção**, não da loja de teste do Portal
do Desenvolvedor. Para produção, o CNPJ precisa ter atividade compatível com a
categoria escolhida (por exemplo, Pet shop `4789-0/04`, Mercado `4712-1/00` ou
`4721-1/02`) e a loja precisa estar ativa no Portal do Parceiro. Se o CNPJ ainda
não tem o CNAE, o caminho é incluir via Redesim com o contador, usar outro CNPJ
ou pedir análise manual ao iFood.

### Checklist de produção

- [ ] Credenciais de produção emitidas
- [ ] `IFOOD_ENV=production` e `IFOOD_MOCK=false`
- [ ] Backend com HTTPS público (obrigatório para webhook)
- [ ] `IFOOD_API_KEY` e `IFOOD_ADMIN_KEY` trocadas
- [ ] Backup do diretório `data/`
- [ ] App configurado com a mesma `IFOOD_API_KEY`
- [ ] Monitoramento do `/health` (uptime)

---

## 4. Como o polling funciona

1. `GET /events/v1.0/events:polling` traz os eventos pendentes da loja
   (`PLC`, `CFM`, `RTP`, `DSP`, `CON`, `CAN`, ...).
2. Cada evento é gravado na tabela `eventos` **antes** de ser processado. Se o
   mesmo evento voltar, ele é ignorado (idempotência).
3. Para eventos de pedido, o backend busca o detalhe em
   `GET /order/v1.0/orders/{id}` e normaliza.
4. Se o pedido está `pendente` e `auto_confirmar=true`, confirma na hora.
5. Só então os eventos são confirmados ao iFood
   (`POST /events/v1.0/events/acknowledgment`). Evento que falhou **não** é
   confirmado e será tentado de novo.

O ciclo roda a cada `IFOOD_POLL_INTERVAL` segundos (padrão 30). O webhook, quando
habilitado no portal, antecipa o recebimento; o polling continua como rede de
segurança.

---

## 5. Endpoints

Autenticação do app: header `x-api-key`.
Administração: header `x-admin-key`.
Documentação interativa: `/docs`.

### App

| Método | Rota | Descrição |
| --- | --- | --- |
| GET | `/api/ifood/status` | Estado do polling e contadores |
| GET | `/api/ifood/pedidos` | Lista pedidos (`situacao`, `empresa_id`, `limite`) |
| GET | `/api/ifood/pedidos/{order_id}` | Detalhe normalizado |
| POST | `/api/ifood/pedidos/{order_id}/confirmar` | Aceita o pedido |
| POST | `/api/ifood/pedidos/{order_id}/pronto` | Pronto para retirada/entrega |
| POST | `/api/ifood/pedidos/{order_id}/despachar` | Saiu para entrega |
| POST | `/api/ifood/pedidos/{order_id}/cancelar` | Solicita cancelamento |
| GET | `/api/ifood/pedidos/{order_id}/motivos-cancelamento` | Códigos de cancelamento |
| POST | `/api/ifood/pedidos/{order_id}/importado` | Marca que o app já importou |
| POST | `/api/ifood/sincronizar` | Força um polling agora |

Exemplo de cancelamento:

```powershell
curl -X POST http://localhost:8107/api/ifood/pedidos/abc-123/cancelar `
  -H "x-api-key: troque-esta-chave" `
  -H "Content-Type: application/json" `
  -d '{"motivo": "Produto em falta", "cancel_code_id": "502"}'
```

### Administração

| Método | Rota | Descrição |
| --- | --- | --- |
| GET | `/api/ifood/integracoes` | Lista integrações (sem expor segredos) |
| POST | `/api/ifood/integracoes` | Cria/atualiza credenciais |
| DELETE | `/api/ifood/integracoes/{empresa_id}` | Remove integração |
| POST | `/api/ifood/integracoes/testar` | Testa o token |
| GET | `/api/ifood/integracoes/merchants` | Lista lojas/`merchantId` das credenciais |

### Webhook

`POST /webhook/ifood` aceita um evento, uma lista ou `{"events": [...]}`.
Se `IFOOD_WEBHOOK_SECRET` estiver preenchido, exige o header
`x-ifood-signature` com HMAC-SHA256 do corpo cru.

> Confirme no portal/contrato da sua integração o nome exato do header de
> assinatura. O código aceita tanto `x-ifood-signature` quanto
> `x-hub-signature-256` (com ou sem prefixo `sha256=`).

---

## 6. Contrato do pedido normalizado

O app recebe algo assim:

```json
{
  "order_id": "abc-123",
  "display_id": "4321",
  "empresa_id": "empresa-1",
  "situacao": "confirmado",
  "status_sugerido": "Em Andamento",
  "cliente": {
    "nome": "Maria Silva",
    "telefone": "5511988887777",
    "documento": "12345678909"
  },
  "endereco": {
    "formatado": "Rua A, 10 - Centro, São Paulo/SP",
    "logradouro": "Rua A",
    "numero": "10",
    "complemento": "Apto 2",
    "bairro": "Centro",
    "cidade": "São Paulo",
    "uf": "SP",
    "cep": "01001000",
    "latitude": -23.5,
    "longitude": -46.6
  },
  "entrega": { "modo": "DELIVERY", "previsao": "2026-12-07T20:30:00Z" },
  "itens": [
    {
      "id": "item-1",
      "nome": "Pizza Grande",
      "quantidade": 1,
      "preco_unitario": 49.9,
      "preco_total": 49.9,
      "observacoes": "Sem cebola",
      "adicionais": [
        { "nome": "Borda catupiry", "quantidade": 1, "preco": 8.0 }
      ]
    }
  ],
  "pagamentos": {
    "prepago": 63.9,
    "pendente": 0,
    "metodos": [
      { "metodo": "CREDIT", "tipo": "ONLINE", "valor": 63.9, "bandeira": "VISA" }
    ]
  },
  "totais": {
    "subtotal": 61.9,
    "taxa_entrega": 7.0,
    "desconto": 5.0,
    "total": 63.9
  },
  "observacoes": "Entregar na portaria"
}
```

Sugestão de importação no Flutter:

1. `GET /api/ifood/pedidos?situacao=pendente` e `situacao=confirmado`.
2. Para cada pedido com `importado=false`, criar `Pedido` com
   `origem='iFood'`, `numero` = `IFD-<display_id>`, `id` local novo.
3. Salvar pelo fluxo normal do `DataService` (local + nuvem + sync).
4. Chamar `POST /api/ifood/pedidos/{order_id}/importado`.
5. Guardar o `order_id` do iFood em um campo/observação para reconciliar.

> A próxima fase implementa exatamente essa ponte como `ifood_service.dart` +
> tela **iFood** no app.

---

## 7. Configuração (`.env`)

| Variável | Padrão | Descrição |
| --- | --- | --- |
| `IFOOD_ENV` | `sandbox` | Rótulo lógico (`sandbox` ou `production`); não troca o host |
| `IFOOD_API_BASE` | `https://merchant-api.ifood.com.br` | Host oficial; só altere se o iFood indicar outro |
| `IFOOD_CLIENT_ID` | — | Credencial do app |
| `IFOOD_CLIENT_SECRET` | — | Credencial do app |
| `IFOOD_MERCHANT_ID` | — | UUID da loja |
| `IFOOD_EMPRESA_ID` | `default` | Empresa correspondente no Êxodo |
| `IFOOD_POLL_INTERVAL` | `30` | Segundos entre pollings (mín. 5) |
| `IFOOD_AUTO_CONFIRM` | `true` | Confirma automaticamente |
| `IFOOD_MOCK` | `false` | Liga o modo demonstração |
| `IFOOD_POLLER_ATIVO` | `true` | Liga o polling em background |
| `IFOOD_API_KEY` | `dev-key` | Chave do app |
| `IFOOD_ADMIN_KEY` | = API key | Chave da administração |
| `IFOOD_WEBHOOK_SECRET` | vazio | Segredo do HMAC do webhook |
| `IFOOD_CORS_ORIGINS` | `*` | Origens permitidas |
| `IFOOD_DB_PATH` | `./data/ifood.db` | Banco SQLite |
| `IFOOD_HTTP_TIMEOUT` | `20` | Timeout das chamadas |
| `IFOOD_PORT` | `8107` | Porta HTTP do serviço |

---

## 8. Deploy em VPS (Docker)

O webhook exige uma URL pública com HTTPS. Exemplo com Docker + Caddy:

```bash
# no servidor
git clone <repo> && cd backend_ifood
cp .env.example .env
nano .env            # credenciais + chaves fortes

docker compose up -d --build
```

`Caddyfile`:

```
ifood.seudominio.com.br {
    reverse_proxy 127.0.0.1:8107
}
```

Depois cadastre `https://ifood.seudominio.com.br/webhook/ifood` no portal do
iFood. Mesmo sem webhook, o serviço funciona só com polling.

Sem Docker:

```bash
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
uvicorn app.main:create_app --factory --host 0.0.0.0 --port 8107
```

---

## 9. Segurança

- Troque `IFOOD_API_KEY` e `IFOOD_ADMIN_KEY` antes de expor o serviço.
- Use **HTTPS** sempre; o webhook não deve trafegar em HTTP puro.
- As credenciais do iFood ficam no SQLite em texto puro. Proteja o arquivo
  (`data/`) e faça backup criptografado. Para múltiplas lojas no mesmo servidor,
  considere migrar o storage para Postgres com criptografia em repouso.
- O endpoint `/webhook/ifood` fica fora da `x-api-key` de propósito (o iFood não
  a envia); proteja-o com `IFOOD_WEBHOOK_SECRET`.

---

## 10. Testes

Da pasta `backend_ifood`:

```powershell
python -m unittest discover -s tests -v
```

Cobertura atual: mapper (normalização), cliente (OAuth, fallback de parâmetros,
renovação de token em 401, polling, ack, ações) e API (auth, sync, status,
webhook idempotente, assinatura HMAC, administração).

---

## 11. Estrutura

```
backend_ifood/
├── app/
│   ├── config.py        # leitura do .env
│   ├── storage.py       # SQLite (integrações, pedidos, eventos)
│   ├── ifood_client.py  # HTTP/OAuth + MockIfoodClient
│   ├── mapper.py        # payload iFood -> contrato Êxodo
│   ├── poller.py        # polling, ack, idempotência, ações
│   └── main.py          # FastAPI
├── tests/
├── run.py
├── requirements.txt
├── Dockerfile
├── docker-compose.yml
└── .env.example
```

No app Flutter:

```
lib/
├── models/ifood_pedido.dart      # contrato normalizado -> Pedido local
├── services/ifood_service.dart   # HTTP + configuração por empresa
└── pages/ifood_page.dart         # lista, filtros, ações e importação
```

---

## 12. Próximas fases

1. **App Flutter — Fase 1 concluída**: tela `iFood`, configuração do backend,
   lista/filtros, ações de status, importação idempotente para
   `Pedido`/`ItemPedido`/`DeliveryInfo` e atualização do status local dos
   pedidos já importados. Próximo passo: importação automática e conciliação
   dos pagamentos do marketplace.
2. **Catálogo**: produtos, preços e disponibilidade (evita pedido de item
   esgotado).
3. **Logística**: rastreio e etiquetas da entrega iFood.
4. **Financeiro**: repasses e conciliação.
5. **Observabilidade**: logs estruturados, métricas e alerta de polling parado.

Cada fase pode ser ligada/desligada sem derrubar as anteriores.
