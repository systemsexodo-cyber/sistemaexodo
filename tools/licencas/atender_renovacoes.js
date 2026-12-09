#!/usr/bin/env node
'use strict';

// Atende os pedidos de renovação feitos pelo cliente na tela de ativação.
//
// O cliente toca em "Solicitar renovação": o pedido fica na tabela
// `licencas_renovacao_pedidos` (migração 024). Aqui você vê a fila e libera o
// computador que pediu. O código gerado é o MESMO EXO-OFF-XXXXXX-XXXXXX preso
// ao ID da máquina (HMAC): só aquele computador consegue aplicá-lo, e o app o
// busca sozinho quando o cliente toca no botão de novo.
//
// Uso:
//   node tools/licencas/atender_renovacoes.js                  (lista a fila)
//   node tools/licencas/atender_renovacoes.js --liberar <id>   (libera um PC)
//   node tools/licencas/atender_renovacoes.js --liberar-todos  (libera a fila)
//   node tools/licencas/atender_renovacoes.js --liberar <id> --dias 15
//
// O ID do computador tem 64 caracteres hexadecimais e aparece na tela de
// ativação do cliente ("ID DESTE COMPUTADOR").
//
// A nuvem é acessada com SUPABASE_URL + chave de serviço, lidas do `.env` do
// projeto (a chave nunca fica no código).

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

// Mesmo segredo do app (lib/services/licenca_instalacao_service.dart) e do
// gerador de código offline: o código é conferido sem internet no cliente.
const SEGREDO = Buffer.from(
  '650f736c0e4bb27c2673aa00ddeff3376fb0ec72e275afdc695b207ac3857d48',
  'hex',
);
const ALFABETO = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const EPOCA = Date.UTC(2020, 0, 1);
const PREFIXO = 'EXO-OFF';
const MAX_DIAS = 30;

function lerArgs(argv) {
  const args = { liberar: '', liberarTodos: false, dias: MAX_DIAS, help: false };
  for (let i = 0; i < argv.length; i++) {
    const atual = argv[i];
    const proximo = argv[i + 1];
    if (atual === '--liberar' || atual === '-l') {
      args.liberar = String(proximo || '').trim().toLowerCase();
      i++;
    } else if (atual === '--liberar-todos' || atual === '--todos') {
      args.liberarTodos = true;
    } else if (atual === '--dias' || atual === '-d') {
      args.dias = Number.parseInt(proximo, 10);
      i++;
    } else if (atual === '--help' || atual === '-h') {
      args.help = true;
    }
  }
  return args;
}

function lerEnv(caminho) {
  const valores = {};
  if (!fs.existsSync(caminho)) return valores;
  for (const linha of fs.readFileSync(caminho, 'utf8').split(/\r?\n/)) {
    const texto = linha.trim();
    if (!texto || texto.startsWith('#')) continue;
    const indice = texto.indexOf('=');
    if (indice <= 0) continue;
    const chave = texto.slice(0, indice).trim();
    let valor = texto.slice(indice + 1).trim();
    if (
      (valor.startsWith('"') && valor.endsWith('"')) ||
      (valor.startsWith("'") && valor.endsWith("'"))
    ) {
      valor = valor.slice(1, -1);
    }
    valores[chave] = valor;
  }
  return valores;
}

/// Gera o código curto preso ao computador, igual ao
/// tools/licencas/gerar_codigo_offline.js.
function gerarCodigo(maquinaId, dias) {
  const agora = new Date();
  const expira = new Date(agora.getTime() + dias * 86400000);
  const dia = Math.floor(
    (Date.UTC(
      expira.getUTCFullYear(),
      expira.getUTCMonth(),
      expira.getUTCDate(),
    ) -
      EPOCA) /
      86400000,
  );

  const mac = crypto
    .createHmac('sha256', SEGREDO)
    .update(`EXODO-OFFLINE-V1|${maquinaId}|${dia}`)
    .digest()
    .subarray(0, 5);

  let valor = BigInt(dia);
  for (const byte of mac) valor = (valor << 8n) | BigInt(byte);

  const caracteres = Array(12).fill('0');
  for (let i = 11; i >= 0; i--) {
    caracteres[i] = ALFABETO[Number(valor & 31n)];
    valor >>= 5n;
  }
  const corpo = caracteres.join('');
  return {
    codigo: `${PREFIXO}-${corpo.slice(0, 6)}-${corpo.slice(6)}`,
    expira,
  };
}

function formatarData(valor) {
  if (!valor) return '-';
  const data = new Date(valor);
  if (Number.isNaN(data.getTime())) return String(valor);
  return data.toLocaleString('pt-BR');
}

async function main() {
  const args = lerArgs(process.argv.slice(2));

  if (args.help) {
    console.log(
      '\nAtender pedidos de renovação Êxodo\n\n' +
        '  (sem parâmetros)   lista os pedidos pendentes\n' +
        '  --liberar, -l      ID do computador a liberar (64 hex)\n' +
        '  --liberar-todos    libera todos os pedidos pendentes\n' +
        '  --dias, -d         validade da liberação (1 a 30, padrão 30)\n',
    );
    return;
  }

  if (
    !Number.isInteger(args.dias) ||
    args.dias < 1 ||
    args.dias > MAX_DIAS
  ) {
    throw new Error(`A validade deve ser de 1 a ${MAX_DIAS} dias.`);
  }
  if (args.liberar && !/^[a-f0-9]{64}$/.test(args.liberar)) {
    throw new Error(
      '--liberar deve ser o ID de 64 caracteres hexadecimais exibido na tela de ativação do cliente.',
    );
  }

  const projetoRoot = path.resolve(__dirname, '..', '..');
  const env = {
    ...lerEnv(path.join(projetoRoot, '.env')),
    ...process.env,
  };
  const supabaseUrl = (env.SUPABASE_URL || '').trim().replace(/\/+$/, '');
  const chave = (
    env.SUPABASE_SERVICE_ROLE_KEY ||
    env.SUPABASE_ANON_KEY ||
    ''
  ).trim();

  if (!supabaseUrl || !chave) {
    throw new Error(
      'Sem SUPABASE_URL/chave para falar com a nuvem. Configure no .env do projeto.',
    );
  }

  const cabecalhos = {
    'Content-Type': 'application/json',
    apikey: chave,
    Authorization: `Bearer ${chave}`,
  };
  const tabela = `${supabaseUrl}/rest/v1/licencas_renovacao_pedidos`;

  async function pedidosPendentes() {
    const resposta = await fetch(
      `${tabela}?status=eq.pendente&select=machine_id,machine_name,empresa_id,license_expira_em,pedidos,atualizado_em&order=atualizado_em.desc`,
      { headers: cabecalhos },
    );
    if (resposta.status === 404) {
      throw new Error(
        'A tabela licencas_renovacao_pedidos não existe na nuvem. Aplique a migração scripts/migrations/024_pedidos_renovacao_licenca.sql.',
      );
    }
    if (!resposta.ok) {
      throw new Error(
        `A nuvem recusou a consulta (HTTP ${resposta.status}): ${await resposta.text()}`,
      );
    }
    return resposta.json();
  }

  async function liberar(maquinaId) {
    const { codigo, expira } = gerarCodigo(maquinaId, args.dias);
    const agora = new Date().toISOString();
    const resposta = await fetch(
      `${tabela}?machine_id=eq.${encodeURIComponent(maquinaId)}`,
      {
        method: 'PATCH',
        headers: { ...cabecalhos, Prefer: 'return=representation' },
        body: JSON.stringify({
          status: 'liberado',
          codigo,
          codigo_expira_em: expira.toISOString(),
          liberado_em: agora,
          atualizado_em: agora,
        }),
      },
    );
    if (!resposta.ok) {
      throw new Error(
        `A nuvem recusou a liberação (HTTP ${resposta.status}): ${await resposta.text()}`,
      );
    }
    const linhas = await resposta.json();
    return { codigo, expira, registrado: Array.isArray(linhas) && linhas.length > 0 };
  }

  if (!args.liberar && !args.liberarTodos) {
    const pedidos = await pedidosPendentes();
    if (pedidos.length === 0) {
      console.log('\nNenhum pedido de renovação pendente.\n');
      return;
    }
    console.log(`\n${pedidos.length} pedido(s) de renovação pendente(s):\n`);
    for (const pedido of pedidos) {
      console.log(`  Computador: ${pedido.machine_id}`);
      console.log(`  Nome:       ${pedido.machine_name || '(sem nome)'}`);
      console.log(`  Empresa:    ${pedido.empresa_id || '(não vinculada)'}`);
      console.log(`  Licença até:${' '}${formatarData(pedido.license_expira_em)}`);
      console.log(`  Pedidos:    ${pedido.pedidos ?? 1} (último em ${formatarData(pedido.atualizado_em)})`);
      console.log(
        `  Liberar:    node tools/licencas/atender_renovacoes.js --liberar ${pedido.machine_id}\n`,
      );
    }
    return;
  }

  const alvos = args.liberarTodos
    ? (await pedidosPendentes()).map((pedido) => pedido.machine_id)
    : [args.liberar];

  if (alvos.length === 0) {
    console.log('\nNenhum pedido pendente para liberar.\n');
    return;
  }

  for (const maquinaId of alvos) {
    const { codigo, expira, registrado } = await liberar(maquinaId);
    console.log(`\nComputador: ${maquinaId}`);
    console.log(`Código:     ${codigo}`);
    console.log(`Válido até: ${expira.toLocaleDateString('pt-BR')}`);
    if (registrado) {
      console.log(
        'Liberado na nuvem: o cliente só precisa tocar de novo em "SOLICITAR RENOVAÇÃO".',
      );
    } else {
      console.log(
        'Atenção: este computador não tem pedido registrado (ou a tabela ainda não existe). ' +
          'O código funciona só nele, mas o app não vai buscá-lo sozinho — envie o código ao cliente.',
      );
    }
  }
  console.log('');
}

main().catch((erro) => {
  console.error('\nERRO: ' + erro.message + '\n');
  process.exitCode = 1;
});
