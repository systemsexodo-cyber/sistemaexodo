# Ollama na VM — servidor da IA do atendente virtual

**Já está rodando** em `~/ollama` na VM (`ubuntu-supabase`), no container
`exodo_ollama`. Antes ele rodava no Windows da loja e o bot o alcançava por
`10.0.2.2:11434` (loopback do host no NAT do VirtualBox). Agora bot e modelo
estão na mesma rede: o Windows não é mais necessário para o WhatsApp responder.

| Item | Valor |
| --- | --- |
| Container | `exodo_ollama` (`ollama/ollama:0.40.21`, CPU) |
| Endereço | `http://ollama:11434` só dentro da rede `evolution-net` |
| Porta pública | nenhuma |
| Modelo | `eobicho` (base `llama3.2:3b`, sem fine-tune) |
| Volume | `ollama_models` (os pesos ficam na VM, ~2 GB) |
| Memória | a VM tem ~5,8 GB; o modelo ocupa ~2,2 GB com o contexto |

Nenhuma porta é publicada: só os containers da rede `evolution-net` falam com
ele. É a mesma escolha da Evolution API (que só sai pelo nginx) — o modelo não
fica exposto na rede da loja nem na internet.

## Subir de novo

```bash
ssh -i ~/.ssh/id_ed25519_vm -p 2222 charles@127.0.0.1
cd ~/ollama
docker compose up -d
docker compose logs -f --tail=50 ollama
```

O container sobe sozinho no boot (`restart: unless-stopped`).

## Ver e recriar o modelo

```bash
docker exec exodo_ollama ollama list
# veio do Modelfile desta pasta (copia em ~/ollama/Modelfile.eobicho)
docker cp ~/ollama/Modelfile.eobicho exodo_ollama:/tmp/Modelfile.eobicho
docker exec exodo_ollama ollama create eobicho -f /tmp/Modelfile.eobicho
```

O `Modelfile.eobicho` tem `FROM llama3.2:3b` e os mesmos parâmetros do modelo
que rodava no Windows (`repeat_penalty 1.1`, `temperature 0.2`, `num_ctx 2048`,
`num_predict 110`, `num_gpu 0`). O bot manda os dele em cada requisição
(`BOT_NUM_CTX`, `BOT_NUM_PREDICT`, `BOT_TEMPERATURE`), então estes são só o
padrão.

Teste direto, sem passar pelo bot:

```bash
docker exec exodo_ollama ollama run eobicho "Diga apenas: ok"
```

## Teste pelo bot

```bash
TOKEN=$(ssh -i ~/.ssh/id_ed25519_vm -p 2222 charles@127.0.0.1 \
  'grep ^BOT_ADMIN_TOKEN= ~/evolution/.env | cut -d= -f2')
curl -s -X POST http://127.0.0.1:8097/chat -H "x-bot-token: $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"text":"Voce entrega no Jardim Sao Judas?"}'
```

A resposta traz `source` e `ms`. `erro_ollama` em `GET /admin/perguntas` quer
dizer que o bot não falou com o modelo: confira `docker ps` do `exodo_ollama`
e `OLLAMA_URL` no `~/evolution/.env` (`http://ollama:11434`).

## Voltar para o Ollama do Windows (reserva)

1. No Windows, deixe o Ollama rodando (`ollama serve`, escutando em
   `127.0.0.1:11434`).
2. Em `~/evolution/.env`, volte `BOT_OLLAMA_URL=http://10.0.2.2:11434`.
3. `docker compose up -d bot`.
4. `docker compose -f ~/ollama/docker-compose.yaml stop` para liberar a RAM.

## Ajustar memória ou paralelismo

O compose fixa `OLLAMA_NUM_PARALLEL=1` e `OLLAMA_MAX_LOADED_MODELS=1` porque a
VM tem 3 vCPU. Se subir a VM, pode aumentar. Se faltar memória, baixe
`BOT_NUM_CTX` no `.env` da Evolution (o contexto é o que mais pesa depois dos
pesos do modelo).
