# Licença de instalação (30 dias por computador)

Primeira liberação do sistema instalado. O setup ativa o computador na nuvem,
recebe uma licença assinada e vale **30 dias**. Vencida, o app só abre depois
de renovar — e a renovação só é emitida com a **mensalidade da competência
paga** (a própria função confere a empresa vinculada).

Proteções:

- a licença é presa ao `MachineGuid` do Windows; copiar o setup ou a pasta
  `C:\SistemaExodo` para outro PC **não** libera o sistema;
- reinstalar no mesmo computador não gera outros 30 dias: a função devolve a
  licença existente e, se estiver vencida, exige renovação;
- o app valida a assinatura **offline** (chave pública embutida), então a
  licença funciona sem internet até o prazo.

## Publicar

1. Aplique as migrações no banco da nuvem (`020`, `021`, `023` e `024` — a
   `023` cria o vínculo do código com a máquina e a `024` a fila de pedidos de
   renovação; rode-as **antes** de publicar a função):

   ```bash
   supabase db push          # ou cole scripts/migrations/020, 021, 023 e 024 no SQL Editor
   ```

2. Configure a chave privada como segredo (a MESMA da licença emergencial,
   `%USERPROFILE%\Documents\ExodoLicencasPrivadas\chave_privada_exodo.pem`):

   ```bash
   supabase secrets set EXODO_LICENSE_PRIVATE_KEY="$(cat chave_privada_exodo.pem)"
   ```

   Opcional — exige um cabeçalho `x-exodo-setup-key` na ativação (dificulta
   distribuir o setup sem a chave combinada):

   ```bash
   supabase secrets set EXODO_LICENSE_SETUP_KEY="uma-chave-combinada"
   ```

   Se usar essa opção, coloque `EXODO_LICENSE_SETUP_KEY=` no `.env` do cliente.

3. Publique a função:

   ```bash
   supabase functions deploy licenca-instalacao --no-verify-jwt
   ```

## Ações (POST JSON)

| Ação        | Corpo                                          | Resultado |
|-------------|------------------------------------------------|-----------|
| `ativar`    | `machine_id`, `machine_name`, `codigo_ativacao` | `{ documento }` (30 dias) |
| `renovar`   | `machine_id`                                    | `{ documento }` (só com mensalidade paga) |
| `liberar`   | `machine_id`, `machine_name`                    | libera pela **própria máquina**, sem login (mensalidade paga); validade até o vencimento |
| `liberar`   | `machine_id`, `machine_name`, `email`, `senha`  | primeira vez, sem vínculo: escolhe a empresa pelo login |
| `vincular`  | `machine_id`, `empresa_id`                      | liga o computador à empresa |
| `consultar` | `machine_id`                                    | status, vencimento e empresa |
| `solicitar` | `machine_id`, `machine_name`                    | `{ status, codigo?, documento? }` — pedido do cliente |

### Pedido de renovação feito pelo cliente

A tela de ativação tem o botão **Solicitar renovação** (ação `solicitar`). Ele
resolve os dois casos sem o cliente precisar ligar para o suporte:

1. **Mensalidade em dia** — a função renova na hora e devolve `{ status:
   "renovado", documento }`, igual ao `renovar`.
2. **Pagamento pendente ou empresa não vinculada** — o pedido fica na tabela
   `licencas_renovacao_pedidos` (migração `024`) com `status: "pendente"`.

O suporte atende a fila com `tools/licencas/atender_renovacoes.js`, que grava
na linha do pedido um código curto `EXO-OFF-XXXXXX-XXXXXX` preso ao
`machine_id`. Na próxima vez que o cliente tocar no botão, a função devolve
`{ status: "liberado", codigo }`; o app confere o MAC (só aquele computador
consegue usar), grava a liberação e abre o sistema.

Quem libera sempre é o dono da chave (o código é gerado localmente pelo
utilitário). O cliente só inicia o pedido — não consegue liberar a própria
máquina.

### Código de ativação (por venda)

`ativar` de um computador **sem licença** exige um código de venda, guardado
na tabela `licencas_ativacao` (migração `021`). O código:

- só pode ser usado **uma vez**, em **um** computador (`usada_por`);
- é consumido antes de a licença ser emitida (duas máquinas com o mesmo código
  não passam as duas);
- pode estar preso a uma empresa (`empresa_id`) — a licença já nasce vinculada,
  e a renovação confere a mensalidade dessa empresa;
- está sempre preso a um computador (`machine_id`, migração `023`): só aquela
  máquina o consome, nas demais a função responde `403 codigo_outra_maquina`;
  código sem `machine_id` é recusado com `403 codigo_sem_maquina` — sem a
  coluna (migração pendente) a função falha fechada com `503 migracao_pendente`;
- pode ser revogado (`revogado`) ou ter prazo (`expira_em`).

Gere os códigos com `tools/licencas/gerar_codigos_ativacao.js`
(`--quantidade`, `--empresa`, `--maquina`, `--dias`, `--sql`).

Reinstalar/atualizar no computador já ativado **não** pede código: a função
reconhece a licença existente daquele `machine_id`. Se ela estiver vencida,
responde `402 licenca_expirada` — renovação é só com pagamento.

O `documento` é `{ payload, assinatura }`, no mesmo formato da licença
emergencial (`type: "instalacao"`), verificado por
`lib/services/licenca_instalacao_service.dart`.

## Nuvem auto-hospedada (Supabase local na VM)

Na stack de `/home/charles/supabase` não existe `supabase secrets`: a chave vai
pelo `.env` do compose, em base64 (uma linha só), porque o arquivo `.env` não
lida bem com o PEM multilinha.

1. Aplique as migrações `020` e `021` no banco da VM:

   ```bash
   docker exec -i supabase-db psql -U postgres -v ON_ERROR_STOP=1 < 020_licencas_instalacao.sql
   docker exec -i supabase-db psql -U postgres -v ON_ERROR_STOP=1 < 021_codigos_ativacao.sql
   docker exec -i supabase-db psql -U postgres -v ON_ERROR_STOP=1 < 023_codigos_ativacao_maquina.sql
   docker exec -i supabase-db psql -U postgres -v ON_ERROR_STOP=1 < 024_pedidos_renovacao_licenca.sql
   ```

2. Copie a função para o volume servido pelo Edge Runtime:

   ```bash
   mkdir -p volumes/functions/licenca-instalacao
   scp .../supabase/functions/licenca-instalacao/index.ts \
       volumes/functions/licenca-instalacao/index.ts
   ```

3. Gere a chave em base64 e grave no `.env` da stack:

   ```bash
   base64 -w0 chave_privada_exodo.pem
   # .env: EXODO_LICENSE_PRIVATE_KEY_B64=<valor>
   ```

   E passe a variável ao serviço `functions` no `docker-compose.yml`:

   ```yaml
   EXODO_LICENSE_PRIVATE_KEY_B64: ${EXODO_LICENSE_PRIVATE_KEY_B64}
   ```

   A função aceita `EXODO_LICENSE_PRIVATE_KEY` (PEM direto, como no Supabase
   hospedado) e, se ele não existir, decodifica `..._B64`.

4. Recarregue o serviço e confira:

   ```bash
   docker compose up -d --force-recreate functions
   docker logs --tail 20 supabase-edge-functions
   ```

   Um `POST /functions/v1/licenca-instalacao` com `action: "consultar"` deve
   responder `404` (computador não ativado) e não `503` (chave ausente).

## Onde a licença fica no cliente

- Instalação: `C:\SistemaExodo\licenca_instalacao.json` (gravado pelo
  `scripts/ativar_instalacao.ps1` no fim do setup).
- Renovação pelo app: mesma pasta + pasta de suporte do aplicativo.

## Limitação conhecida

A primeira ativação exige um código por venda, mas ainda não existe controle
de **quantidade de computadores por empresa** no Portal Êxodo: quem tiver um
código válido ativa um computador, e o suporte revoga código perdido pelo SQL
(`update licencas_ativacao set revogado = true where codigo = '...'`). Boa
prática: um código por venda, sempre com `--empresa` e, quando o suporte já
conhece o ID do computador, também com `--maquina` — assim o código não serve
para outra máquina nem que vazasse.
