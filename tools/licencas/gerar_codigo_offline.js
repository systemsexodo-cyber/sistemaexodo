#!/usr/bin/env node
'use strict';

// Gera o CÓDIGO CURTO de liberação offline (EXO-OFF-XXXXXX-XXXXXX).
//
// Use quando o cliente está sem internet (ou a nuvem de licenças não responde)
// e a licença venceu: o app confere este código sozinho, sem rede.
//
// O código é preso ao ID do computador mostrado na tela de ativação e vale até
// o FIM de um dia (no máximo 30 dias à frente). Para ele casar com a
// mensalidade, informe o dia do vencimento com `--ate`.
//
// Uso:
//   node tools/licencas/gerar_codigo_offline.js <ID_DO_COMPUTADOR> [dias]
//   node tools/licencas/gerar_codigo_offline.js <ID_DO_COMPUTADOR> --ate AAAA-MM-DD
//
// Exemplos:
//   node tools/licencas/gerar_codigo_offline.js a1b2...64caracteres... --ate 2026-12-11
//   node tools/licencas/gerar_codigo_offline.js a1b2...64caracteres... 7
const crypto = require('node:crypto');

// Mesmo segredo do app (lib/services/licenca_instalacao_service.dart).
const SEGREDO = Buffer.from(
  '650f736c0e4bb27c2673aa00ddeff3376fb0ec72e275afdc695b207ac3857d48',
  'hex',
);
const ALFABETO = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const EPOCA = Date.UTC(2020, 0, 1);
const PREFIXO = 'EXO-OFF';
const MAX_DIAS = 30;

function diaUtc(data) {
  const base = Date.UTC(
    data.getUTCFullYear(),
    data.getUTCMonth(),
    data.getUTCDate(),
  );
  return Math.floor((base - EPOCA) / 86400000);
}

/// `AAAA-MM-DD` -> instante UTC daquele dia (ou null se a data não existe).
function lerData(texto) {
  const partes = /^(\d{4})-(\d{2})-(\d{2})$/.exec(texto);
  if (!partes) return null;
  const ano = Number(partes[1]);
  const mes = Number(partes[2]);
  const dia = Number(partes[3]);
  const data = new Date(Date.UTC(ano, mes - 1, dia));
  if (
    data.getUTCFullYear() !== ano ||
    data.getUTCMonth() !== mes - 1 ||
    data.getUTCDate() !== dia
  ) {
    return null;
  }
  return data;
}

function montarCodigo(maquinaId, dia) {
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
  return `${PREFIXO}-${corpo.slice(0, 6)}-${corpo.slice(6)}`;
}

function formatar(data) {
  return data.toLocaleDateString('pt-BR', { timeZone: 'UTC' });
}

function lerArgs(argv) {
  const args = { maquina: '', dias: MAX_DIAS, ate: null, ajuda: false };
  const restantes = [];
  for (let i = 0; i < argv.length; i++) {
    const atual = argv[i];
    if (atual === '--ate' || atual === '-a') {
      args.ate = String(argv[i + 1] || '').trim();
      i++;
    } else if (atual === '--dias' || atual === '-d') {
      args.dias = Number.parseInt(argv[i + 1], 10);
      i++;
    } else if (atual === '--help' || atual === '-h') {
      args.ajuda = true;
    } else {
      restantes.push(atual);
    }
  }
  args.maquina = String(restantes[0] || '').trim().toLowerCase();
  // Compatibilidade: `... <maquina> 15` continua valendo.
  if (restantes.length > 1) args.dias = Number.parseInt(restantes[1], 10);
  return args;
}

function main() {
  const args = lerArgs(process.argv.slice(2));

  if (args.ajuda) {
    console.log(
      'Uso: node tools/licencas/gerar_codigo_offline.js <ID_DO_COMPUTADOR> [dias]\n' +
        '     node tools/licencas/gerar_codigo_offline.js <ID_DO_COMPUTADOR> --ate AAAA-MM-DD',
    );
    return;
  }

  if (!/^[a-f0-9]{64}$/.test(args.maquina)) {
    console.error(
      'Informe o ID do computador mostrado na tela de ativação (64 caracteres hexadecimais).',
    );
    console.error(
      'Uso: node tools/licencas/gerar_codigo_offline.js <ID_DO_COMPUTADOR> [dias|--ate AAAA-MM-DD]',
    );
    process.exitCode = 2;
    return;
  }

  const agora = new Date();
  let dia;
  if (args.ate !== null) {
    const alvo = lerData(args.ate);
    if (alvo === null) {
      console.error('Data inválida em --ate. Use AAAA-MM-DD (ex.: 2026-12-11).');
      process.exitCode = 2;
      return;
    }
    dia = diaUtc(alvo);
  } else {
    if (!Number.isInteger(args.dias) || args.dias < 1) {
      console.error('A validade deve ser de 1 a ' + MAX_DIAS + ' dias.');
      process.exitCode = 2;
      return;
    }
    const alvo = new Date(agora.getTime() + args.dias * 86400000);
    dia = diaUtc(alvo);
  }

  // O app libera até o FIM do dia gravado no código.
  const ultimoDia = new Date(EPOCA + (dia + 1) * 86400000 - 1);
  const diasValidade = Math.ceil(
    (ultimoDia.getTime() - agora.getTime()) / 86400000,
  );
  if (diasValidade < 1 || diasValidade > MAX_DIAS) {
    console.error(
      `A data final precisa ficar entre hoje e ${MAX_DIAS} dias à frente` +
        (args.ate ? ' (o app só aceita até 30 dias por licença).' : '.'),
    );
    process.exitCode = 2;
    return;
  }

  const codigo = montarCodigo(args.maquina, dia);
  console.log('\nCODIGO DE LIBERACAO OFFLINE');
  console.log('Computador: ' + args.maquina);
  console.log('Valido ate: ' + formatar(ultimoDia) + ' (fim do dia)');
  console.log('\n  ' + codigo + '\n');
  console.log(
    'No cliente: tela de ativacao > campo "Código de ativação" > cole o codigo > ATIVAR.',
  );
  console.log(
    'O codigo so funciona nesse computador e ate a data acima; nao consulta internet.',
  );
  console.log('Para casar com a mensalidade, use --ate com o dia do vencimento.\n');
}

main();
