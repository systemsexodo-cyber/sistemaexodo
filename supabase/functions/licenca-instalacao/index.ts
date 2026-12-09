// ============================================================================
// licenca-instalacao
// ============================================================================
// Emite a licença de instalação (30 dias), amarrada ao computador, e renova
// depois do pagamento da mensalidade.
//
// A assinatura usa a MESMA chave privada da licença emergencial (pasta
// protegida do dono do sistema). Aqui ela vive como segredo do Supabase:
//
//   supabase secrets set EXODO_LICENSE_PRIVATE_KEY="$(cat chave_privada_exodo.pem)"
//
// O app valida a licença OFFLINE com a chave pública embutida
// (lib/services/licenca_emergencia_service.dart), então a instalação continua
// abrindo sem internet enquanto a licença estiver no prazo.
//
// Ações (POST, JSON):
//   ativar    { machine_id, machine_name }
//   renovar   { machine_id }
//   vincular  { machine_id, empresa_id }
//   consultar { machine_id }
//   solicitar { machine_id, machine_name }
//             pedido de renovação feito pelo próprio cliente: renova na hora
//             quando a mensalidade está em dia; senão registra o pedido em
//             `licencas_renovacao_pedidos` e devolve, nas chamadas seguintes,
//             o código de liberação gerado para AQUELE computador.
//   liberar   { machine_id, machine_name }        -> libera pela própria máquina
//   liberar   { machine_id, machine_name, email, senha, empresa_id? }
//             liberação SEM código emitido no portal: o cliente digita o
//             login do sistema na tela de ativação e a função confere na
//             tabela `usuarios` (mesma senha do login) e a mensalidade da
//             empresa. Em dia, emite/renova na hora (validade = vencimento da
//             mensalidade paga) e registra um código automático em
//             `licencas_ativacao` só para auditoria.
// ============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { sign } from "node:crypto";
// No Edge Runtime auto-hospedado o Buffer não é global.
import { Buffer } from "node:buffer";

type JsonObject = Record<string, unknown>;

type Empresa = {
  id: string;
  configuracoes: JsonObject | null;
};

const DIAS_LICENCA = 30;

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, x-exodo-setup-key",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const supabaseUrl = Deno.env.get("SUPABASE_URL");
const supabaseServiceRoleKey =
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? Deno.env.get("SERVICE_ROLE_KEY");

// No Supabase auto-hospedado a chave vem do docker-compose/.env, onde quebra de
// linha dá problema: aceita o PEM em base64 (uma linha só) como alternativa.
function lerChavePrivada(): string {
  const direta = (Deno.env.get("EXODO_LICENSE_PRIVATE_KEY") ?? "").trim();
  if (direta) return direta;
  const base64 = (Deno.env.get("EXODO_LICENSE_PRIVATE_KEY_B64") ?? "").trim();
  if (!base64) return "";
  try {
    return new TextDecoder().decode(
      Uint8Array.from(atob(base64), (caractere) => caractere.charCodeAt(0)),
    );
  } catch {
    console.error("[licenca-instalacao] EXODO_LICENSE_PRIVATE_KEY_B64 inválida.");
    return "";
  }
}

const chavePrivada = lerChavePrivada();
// Opcional: se configurado, a ativação só aceita setup com a chave combinada.
// Serve para parar distribuição do setup sem precisar republicar o app.
const chaveSetup = Deno.env.get("EXODO_LICENSE_SETUP_KEY") ?? "";

if (!supabaseUrl || !supabaseServiceRoleKey) {
  throw new Error("Faltam as credenciais do Supabase no Edge Runtime.");
}

const supabase = createClient(supabaseUrl, supabaseServiceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false },
});

function jsonResponse(body: JsonObject, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function agoraSp(): { ano: number; mes: number; dia: number } {
  const partes = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date());
  const data = Object.fromEntries(
    partes.map((parte) => [parte.type, parte.value]),
  );
  return {
    ano: Number(data.year),
    mes: Number(data.month),
    dia: Number(data.day),
  };
}

/// Dia do vencimento mensal a partir de `configuracoes.data_cobranca`.
///
/// O campo pode vir como data completa (`2027-03-11`), como dia solto (`11`)
/// ou como data por extenso aceita pelo `Date`. Antes o código usava
/// `parseInt` primeiro, e uma data completa virava o ANO (2027 → dia 28):
/// a nuvem exigia a competência de um jeito e a tela de bloqueio do app de
/// outro. Aqui a data completa manda.
function diaDoVencimento(configuracoes: JsonObject): number | null {
  const bruto = String(
    configuracoes.data_cobranca ?? configuracoes.dataCobranca ?? "",
  ).trim();
  if (!bruto) return null;

  let dia: number | null = null;
  const dataIso = /^(\d{4})-(\d{1,2})-(\d{1,2})/.exec(bruto);
  if (dataIso) {
    dia = Number(dataIso[3]);
  } else {
    const numero = Number.parseInt(bruto, 10);
    if (Number.isFinite(numero)) {
      dia = numero;
    } else {
      const data = new Date(bruto);
      if (!Number.isNaN(data.getTime())) dia = data.getUTCDate();
    }
  }

  if (dia === null || !Number.isFinite(dia) || dia <= 0) return null;
  // Fevereiro: vencimento depois do dia 28 nunca chega em todo mês.
  return dia > 28 ? 28 : dia;
}

function competenciaNecessaria(configuracoes: JsonObject): string | null {
  const diaVencimento = diaDoVencimento(configuracoes);
  if (diaVencimento === null) return null;

  const hoje = agoraSp();
  let ano = hoje.ano;
  let mes = hoje.mes;
  if (hoje.dia < diaVencimento) {
    mes -= 1;
    if (mes === 0) {
      mes = 12;
      ano -= 1;
    }
  }
  return `${ano}-${String(mes).padStart(2, "0")}`;
}

/// Mesma regra da tela de bloqueio (lib/models/empresa.dart): a renovação só
/// acontece quando a mensalidade da competência corrente está quitada.
function mensalidadeEmDia(configuracoes: JsonObject | null): {
  ok: boolean;
  motivo: string;
} {
  const configs = configuracoes ?? {};
  if (configs.bloqueado === true || configs.bloqueado === "true") {
    return { ok: false, motivo: "A empresa está bloqueada no portal." };
  }
  if (configs.status_pagamento === "inadimplente") {
    return { ok: false, motivo: "A empresa está marcada como inadimplente." };
  }

  const ultimoMesPago = String(configs.ultimo_mes_pago ?? "").trim();
  const competencia = competenciaNecessaria(configs);
  if (competencia) {
    if (!ultimoMesPago || ultimoMesPago < competencia) {
      return {
        ok: false,
        motivo: `Mensalidade de ${competencia} não confirmada.`,
      };
    }
    return { ok: true, motivo: "" };
  }

  if (configs.status_pagamento === "pago" && ultimoMesPago) {
    return { ok: true, motivo: "" };
  }
  return {
    ok: false,
    motivo: "Mensalidade não confirmada no portal.",
  };
}

/// Validade da licença seguindo a MENSALIDADE, não "hoje + 30 dias".
///
/// A tela de bloqueio do app (lib/models/empresa.dart) exige a competência do
/// mês seguinte quando chega o dia do vencimento: com vencimento dia 11 e
/// `ultimo_mes_pago = 2026-11`, em 11/12 a competência exigida passa a ser
/// 2026-12. Então a licença vale até 00:00 (São Paulo) desse dia — o sistema
/// trava no mesmo instante em que a mensalidade vira pendente.
///
/// O app recusa documento com prazo acima de 30 dias (proteção do validador),
/// por isso o resultado é limitado a 30 dias quando a competência paga está
/// muito à frente. Sem `data_cobranca`/`ultimo_mes_pago`, mantém os 30 dias.
function expiracaoPelaMensalidade(configuracoes: JsonObject | null): string {
  const configs = configuracoes ?? {};
  const ultimoMesPago = String(configs.ultimo_mes_pago ?? "").trim();
  const competencia = /^(\d{4})-(\d{2})$/.exec(ultimoMesPago);
  const diaVencimento = diaDoVencimento(configs);

  if (!competencia || diaVencimento === null) {
    return isoEmDias(DIAS_LICENCA);
  }

  const ano = Number(competencia[1]);
  const mes = Number(competencia[2]);
  if (mes < 1 || mes > 12) return isoEmDias(DIAS_LICENCA);
  const alvoAno = mes === 12 ? ano + 1 : ano;
  const alvoMes = mes === 12 ? 1 : mes + 1;

  // 00:00 em São Paulo = 03:00 UTC (o Brasil não tem mais horário de verão).
  const expira = new Date(
    Date.UTC(alvoAno, alvoMes - 1, diaVencimento, 3, 0, 0, 0),
  );
  const agora = Date.now();
  if (!Number.isFinite(expira.getTime()) || expira.getTime() <= agora) {
    // Competência já vencida (pagamento atrasado): não inventa prazo extra.
    return isoEmDias(DIAS_LICENCA);
  }
  const limite = agora + DIAS_LICENCA * 86_400_000;
  return new Date(Math.min(expira.getTime(), limite)).toISOString();
}

function assinar(payload: JsonObject): string {
  // A ordem das chaves e o JSON compacto fazem parte do documento assinado.
  // O app remonta o MESMO objeto antes de verificar a assinatura.
  return sign(
    "RSA-SHA256",
    Buffer.from(JSON.stringify(payload), "utf8"),
    chavePrivada,
  ).toString("base64");
}

type LicencaRow = {
  machine_id: string;
  machine_name: string | null;
  empresa_id: string | null;
  license_id: string;
  emitida_em: string;
  expira_em: string;
  renovacoes: number | null;
  bloqueada: boolean | null;
};

async function buscarLicenca(machineId: string): Promise<LicencaRow | null> {
  const { data, error } = await supabase
    .from("licencas_instalacao")
    .select(
      "machine_id, machine_name, empresa_id, license_id, emitida_em, expira_em, renovacoes, bloqueada",
    )
    .eq("machine_id", machineId)
    .maybeSingle();
  if (error) throw new Error("Não foi possível consultar a licença.");
  return data as LicencaRow | null;
}

function documento(row: LicencaRow, machineName: string): JsonObject {
  const payload: JsonObject = {
    version: 1,
    type: "instalacao",
    company_id: "",
    machine_id: row.machine_id,
    machine_name: machineName || row.machine_name || "",
    issued_at: row.emitida_em,
    expires_at: row.expira_em,
    license_id: row.license_id,
  };
  return { payload, assinatura: assinar(payload) };
}

function isoEmDias(dias: number): string {
  return new Date(Date.now() + dias * 86_400_000).toISOString();
}

type PedidoRenovacao = {
  machine_id: string;
  machine_name: string | null;
  empresa_id: string | null;
  license_expira_em: string | null;
  status: string;
  codigo: string | null;
  codigo_expira_em: string | null;
  pedidos: number | null;
  atualizado_em: string | null;
};

/// O pedido só existe depois da migração 024. Sem a tabela, a renovação
/// automática continua funcionando — por isso o erro 42P01 vira `null` em vez
/// de derrubar a função inteira.
async function buscarPedidoRenovacao(
  machineId: string,
): Promise<PedidoRenovacao | null> {
  const { data, error } = await supabase
    .from("licencas_renovacao_pedidos")
    .select(
      "machine_id, machine_name, empresa_id, license_expira_em, status, codigo, codigo_expira_em, pedidos, atualizado_em",
    )
    .eq("machine_id", machineId)
    .maybeSingle();
  if (error) {
    if (error.code === "42P01") return null;
    throw new Error("Não foi possível consultar o pedido de renovação.");
  }
  return data as PedidoRenovacao | null;
}

async function registrarPedidoRenovacao(
  machineId: string,
  machineName: string,
  existente: LicencaRow | null,
  pedido: PedidoRenovacao | null,
): Promise<PedidoRenovacao | null> {
  const agora = new Date().toISOString();
  const { data, error } = await supabase
    .from("licencas_renovacao_pedidos")
    .upsert(
      {
        machine_id: machineId,
        machine_name: machineName || existente?.machine_name || "",
        empresa_id: existente?.empresa_id ?? null,
        license_expira_em: existente?.expira_em ?? null,
        status: "pendente",
        // Pedido novo invalida a liberação antiga (código já vencido).
        codigo: null,
        codigo_expira_em: null,
        pedidos: (pedido?.pedidos ?? 0) + 1,
        atualizado_em: agora,
      },
      { onConflict: "machine_id" },
    )
    .select("machine_id, status, pedidos, atualizado_em")
    .maybeSingle();
  if (error) {
    if (error.code === "42P01") return null;
    throw new Error("Não foi possível registrar o pedido de renovação.");
  }
  return data as PedidoRenovacao | null;
}

type ResultadoRenovacao =
  | { ok: true; documento: JsonObject; expiraEm: string }
  | { ok: false; status: number; erro: string; codigo: string; empresaId?: string };

/// Emite +30 dias para uma licença existente. Só passa com a mensalidade da
/// competência em dia (mesma regra da tela de bloqueio).
async function renovarLicenca(
  existente: LicencaRow,
  machineName: string,
): Promise<ResultadoRenovacao> {
  if (existente.bloqueada) {
    return {
      ok: false,
      status: 403,
      erro: "Licença bloqueada pelo suporte.",
      codigo: "licenca_bloqueada",
    };
  }
  if (!existente.empresa_id) {
    return {
      ok: false,
      status: 409,
      erro: "Entre no sistema uma vez para vincular este computador à empresa.",
      codigo: "empresa_nao_vinculada",
    };
  }

  const { data: empresaBruta, error } = await supabase
    .from("empresas")
    .select("id, configuracoes")
    .eq("id", existente.empresa_id)
    .maybeSingle();
  if (error) throw new Error("Não foi possível consultar a empresa.");
  const empresa = empresaBruta as Empresa | null;
  if (!empresa) {
    return {
      ok: false,
      status: 404,
      erro: "Empresa não encontrada na nuvem.",
      codigo: "empresa_nao_encontrada",
    };
  }

  const pagamento = mensalidadeEmDia(empresa.configuracoes);
  if (!pagamento.ok) {
    return {
      ok: false,
      status: 402,
      erro: pagamento.motivo,
      codigo: "pagamento_pendente",
      empresaId: empresa.id,
    };
  }

  const emitida = new Date().toISOString();
  const expira = expiracaoPelaMensalidade(empresa.configuracoes);
  const licenseId = crypto.randomUUID();
  const renovacoes = (existente.renovacoes ?? 0) + 1;

  const { error: erroUpdate } = await supabase
    .from("licencas_instalacao")
    .update({
      license_id: licenseId,
      emitida_em: emitida,
      expira_em: expira,
      renovacoes,
      machine_name: machineName || existente.machine_name || "",
      atualizada_em: emitida,
    })
    .eq("machine_id", existente.machine_id);
  if (erroUpdate) throw new Error("Não foi possível renovar a licença.");

  await supabase.from("licencas_instalacao_historico").insert({
    machine_id: existente.machine_id,
    empresa_id: existente.empresa_id,
    acao: "renovacao",
    license_id: licenseId,
    emitida_em: emitida,
    expira_em: expira,
  });

  const row: LicencaRow = {
    ...existente,
    license_id: licenseId,
    emitida_em: emitida,
    expira_em: expira,
    renovacoes,
    machine_name: machineName || existente.machine_name,
  };
  return {
    ok: true,
    documento: documento(row, machineName),
    expiraEm: expira,
  };
}

// O código é guardado sem hífens e em maiúsculas; o cliente pode digitar de
// qualquer jeito (ex.: "exo-7f2k-9m4q-8pxr" ou "7f2k 9m4q 8pxr"). O prefixo
// EXO é só de exibição e precisa sair: o alfabeto gerado não tem a letra O,
// então nenhum código real começa com "EXO".
function normalizarCodigo(valor: unknown): string {
  const limpo = String(valor ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  return limpo.startsWith("EXO") ? limpo.slice(3) : limpo;
}

type UsuarioLogin = {
  email: string | null;
  senha: string | null;
  empresa_id: string | null;
  ativo: boolean | null;
};

// Código de auditoria da liberação automática (não é entregue a ninguém): fica
// registrado em `licencas_ativacao` já consumido por este computador, para o
// portal mostrar de onde veio a licença.
const ALFABETO_CODIGO = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

function codigoAutomatico(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(12));
  let saida = "";
  for (const byte of bytes) saida += ALFABETO_CODIGO[byte % ALFABETO_CODIGO.length];
  return saida;
}

type CodigoAtivacao = {
  codigo: string;
  empresa_id: string | null;
  machine_id: string | null;
  revogado: boolean | null;
  expira_em: string | null;
  usada_por: string | null;
};

/// Empresa dona deste computador, sem pedir login ao cliente.
///
/// A ordem importa: a licença já gravada manda; depois o código de venda
/// emitido para este computador (ele nasce preso a uma empresa) e, por fim, o
/// pedido de renovação feito por ele. O vínculo vem sempre do que a nuvem já
/// registrou para a máquina — nunca de um `empresa_id` mandado pelo app.
async function empresaDoComputador(
  machineId: string,
  existente: LicencaRow | null,
): Promise<string | null> {
  const daLicenca = String(existente?.empresa_id ?? "").trim();
  if (daLicenca) return daLicenca;

  try {
    const { data } = await supabase
      .from("licencas_ativacao")
      .select("empresa_id")
      .eq("machine_id", machineId)
      .not("empresa_id", "is", null)
      .order("criado_em", { ascending: false })
      .limit(1);
    const porCodigo = String(
      ((data ?? []) as { empresa_id: string | null }[])[0]?.empresa_id ?? "",
    ).trim();
    if (porCodigo) return porCodigo;
  } catch (_) {
    // Nuvem antiga (sem a coluna): tenta a próxima fonte.
  }

  try {
    const { data } = await supabase
      .from("licencas_renovacao_pedidos")
      .select("empresa_id")
      .eq("machine_id", machineId)
      .not("empresa_id", "is", null)
      .limit(1);
    const porPedido = String(
      ((data ?? []) as { empresa_id: string | null }[])[0]?.empresa_id ?? "",
    ).trim();
    if (porPedido) return porPedido;
  } catch (_) {
    // Sem a tabela de pedidos: fica sem vínculo e o cliente usa o código.
  }

  return null;
}

/// Emite ou renova a licença de uma empresa já conferida. Serve aos dois
/// caminhos de `liberar`: o normal (só a máquina) e o de quem entrou com
/// e-mail e senha para escolher a empresa na primeira vez.
async function liberarEmpresa(
  machineId: string,
  machineName: string,
  existente: LicencaRow | null,
  empresaAlvo: string,
): Promise<Response> {
  const { data: empresaBruta, error: erroEmpresa } = await supabase
    .from("empresas")
    .select("id, razao_social, configuracoes")
    .eq("id", empresaAlvo)
    .maybeSingle();
  if (erroEmpresa) throw new Error("Não foi possível consultar a empresa.");
  const empresa = empresaBruta as
    | (Empresa & { razao_social?: string | null })
    | null;
  if (!empresa) {
    return jsonResponse(
      { erro: "Empresa não encontrada na nuvem.", codigo: "empresa_nao_encontrada" },
      404,
    );
  }

  const pagamento = mensalidadeEmDia(empresa.configuracoes);
  if (!pagamento.ok) {
    return jsonResponse(
      {
        erro: pagamento.motivo,
        codigo: "pagamento_pendente",
        empresa_id: empresa.id,
        empresa_nome: String(empresa.razao_social ?? ""),
      },
      402,
    );
  }

  const emitida = new Date().toISOString();
  const expira = expiracaoPelaMensalidade(empresa.configuracoes);
  const licenseId = crypto.randomUUID();
  const renovacoes = (existente?.renovacoes ?? 0) + (existente ? 1 : 0);

  if (existente) {
    const { error } = await supabase
      .from("licencas_instalacao")
      .update({
        empresa_id: empresaAlvo,
        license_id: licenseId,
        emitida_em: emitida,
        expira_em: expira,
        renovacoes,
        machine_name: machineName || existente.machine_name || "",
        atualizada_em: emitida,
      })
      .eq("machine_id", machineId);
    if (error) throw new Error("Não foi possível renovar a licença.");
  } else {
    const { error } = await supabase.from("licencas_instalacao").insert({
      machine_id: machineId,
      machine_name: machineName,
      empresa_id: empresaAlvo,
      license_id: licenseId,
      emitida_em: emitida,
      expira_em: expira,
    });
    if (error) throw new Error("Não foi possível registrar a licença.");
  }

  await supabase.from("licencas_instalacao_historico").insert({
    machine_id: machineId,
    empresa_id: empresaAlvo,
    acao: existente ? "renovacao_online" : "ativacao_online",
    license_id: licenseId,
    emitida_em: emitida,
    expira_em: expira,
  });

  // Código automático: já nasce consumido por este computador, então não
  // pode ser usado em outro PC. Serve para o portal mostrar a origem.
  try {
    await supabase.from("licencas_ativacao").insert({
      codigo: codigoAutomatico(),
      empresa_id: empresaAlvo,
      machine_id: machineId,
      observacao: "Liberação automática (mensalidade em dia)",
      usada_por: machineId,
      usada_em: emitida,
    });
  } catch (_) {
    // Auditoria não pode derrubar a liberação do cliente.
  }

  const row: LicencaRow = {
    machine_id: machineId,
    machine_name: machineName || existente?.machine_name || "",
    empresa_id: empresaAlvo,
    license_id: licenseId,
    emitida_em: emitida,
    expira_em: expira,
    renovacoes,
    bloqueada: false,
  };
  return jsonResponse({
    ok: true,
    renovada: Boolean(existente),
    empresa_id: empresaAlvo,
    empresa_nome: String(empresa.razao_social ?? ""),
    documento: documento(row, machineName),
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return jsonResponse({ erro: "Método não permitido." }, 405);
  }
  if (!chavePrivada) {
    console.error("[licenca-instalacao] EXODO_LICENSE_PRIVATE_KEY ausente.");
    return jsonResponse(
      { erro: "Licenciamento indisponível: chave de assinatura não configurada." },
      503,
    );
  }
  if (chaveSetup && req.headers.get("x-exodo-setup-key") !== chaveSetup) {
    return jsonResponse({ erro: "Setup não autorizado." }, 403);
  }

  let corpo: JsonObject;
  try {
    corpo = await req.json();
  } catch {
    return jsonResponse({ erro: "Corpo inválido." }, 400);
  }

  const acao = String(corpo.action ?? "").trim().toLowerCase();
  const machineId = String(corpo.machine_id ?? "").trim().toLowerCase();
  const machineName = String(corpo.machine_name ?? "").trim().slice(0, 100);
  const empresaId = String(corpo.empresa_id ?? "").trim();
  const codigoAtivacao = normalizarCodigo(corpo.codigo_ativacao);

  if (!/^[a-f0-9]{64}$/.test(machineId)) {
    return jsonResponse({ erro: "ID do computador inválido." }, 400);
  }

  try {
    const existente = await buscarLicenca(machineId);

    if (acao === "consultar") {
      if (!existente) {
        return jsonResponse({ erro: "Este computador ainda não foi ativado." }, 404);
      }
      return jsonResponse({
        status: new Date(existente.expira_em) > new Date() ? "valida" : "expirada",
        expira_em: existente.expira_em,
        empresa_id: existente.empresa_id,
        renovacoes: existente.renovacoes ?? 0,
        bloqueada: existente.bloqueada ?? false,
      });
    }

    if (acao === "vincular") {
      if (!existente) {
        return jsonResponse({ erro: "Ative o computador primeiro." }, 404);
      }
      // O código de venda já pode ter prendido o computador à empresa certa.
      // Nesse caso o login em outra empresa NÃO troca o vínculo: só preenche
      // quando a licença ainda está sem empresa.
      if (empresaId && !existente.empresa_id) {
        const { error } = await supabase
          .from("licencas_instalacao")
          .update({ empresa_id: empresaId, atualizada_em: new Date().toISOString() })
          .eq("machine_id", machineId);
        if (error) throw new Error("Não foi possível vincular a empresa.");
      }
      return jsonResponse({ ok: true, empresa_id: empresaId });
    }

    if (acao === "liberar") {
      const email = String(corpo.email ?? "").trim().toLowerCase();
      const senha = String(corpo.senha ?? "").trim();
      // Com login = cliente de primeira viagem escolhendo a empresa pelo
      // usuário; sem login = o caminho normal (a máquina já sabe a empresa).
      const comLogin = email.length >= 2 && senha.length >= 3;
      if (existente?.bloqueada) {
        return jsonResponse(
          { erro: "Licença bloqueada pelo suporte.", codigo: "licenca_bloqueada" },
          403,
        );
      }

      // Caminho principal, sem e-mail nem senha: a empresa vem do vínculo que
      // já existe para ESTE computador (licença anterior, código de venda
      // emitido para ele ou pedido de renovação feito por ele).
      let empresaAlvo = "";
      if (!comLogin) {
        const vinculada = await empresaDoComputador(machineId, existente);
        if (!vinculada) {
          return jsonResponse(
            {
              erro:
                "Este computador ainda não está ligado a uma empresa. Ative " +
                "uma vez com o código que veio na compra; depois a liberação " +
                "é automática, sem e-mail e senha.",
              codigo: "maquina_nao_vinculada",
            },
            409,
          );
        }
        empresaAlvo = vinculada;
      }

      if (comLogin) {

      // O login do app aceita tanto o e-mail completo quanto o usuário sem
      // domínio ("user", "carlos"...). A nuvem guarda as duas formas.
      const usuarioCurto = email.includes("@") ? email.split("@")[0] : email;
      const { data: usuariosBrutos, error: erroUsuarios } = await supabase
        .from("usuarios")
        .select("email, senha, empresa_id, ativo")
        .in("email", [...new Set([email, usuarioCurto])])
        .limit(50);
      if (erroUsuarios) throw new Error("Não foi possível conferir o login.");

      const conferem = ((usuariosBrutos ?? []) as UsuarioLogin[]).filter(
        (u) => String(u.senha ?? "").trim() === senha && u.ativo !== false,
      );
      if (conferem.length === 0) {
        return jsonResponse(
          {
            erro:
              "E-mail/usuário ou senha inválidos. Use o mesmo login do sistema.",
            codigo: "credenciais_invalidas",
          },
          401,
        );
      }

      let candidatas = [
        ...new Set(
          conferem
            .map((u) => String(u.empresa_id ?? "").trim())
            .filter((id) => id.length > 0),
        ),
      ];
      if (empresaId) {
        if (!candidatas.includes(empresaId)) {
          return jsonResponse(
            {
              erro: "Este login não pertence à empresa informada.",
              codigo: "empresa_nao_pertence",
            },
            403,
          );
        }
        candidatas = [empresaId];
      }
      if (candidatas.length === 0) {
        return jsonResponse(
          {
            erro:
              "Este login não está ligado a uma empresa. Entre no sistema uma " +
              "vez ou fale com o suporte.",
            codigo: "empresa_nao_vinculada",
          },
          409,
        );
      }
      if (candidatas.length > 1) {
        const { data: empresasBrutas } = await supabase
          .from("empresas")
          .select("id, razao_social")
          .in("id", candidatas);
        const nomes = new Map<string, string>();
        for (const e of (empresasBrutas ?? []) as { id: string; razao_social: string | null }[]) {
          nomes.set(String(e.id), String(e.razao_social ?? ""));
        }
        return jsonResponse(
          {
            erro:
              "Este login vale para mais de uma empresa. Escolha a empresa " +
              "deste computador.",
            codigo: "empresa_ambigua",
            empresas: candidatas.map((id) => ({ id, nome: nomes.get(id) || id })),
          },
          409,
        );
      }

      empresaAlvo = candidatas[0];
      // O computador não troca de empresa: se a licença já nasceu presa a uma
      // empresa, só ela pode liberar (mesma regra do vínculo do código).
      if (existente?.empresa_id && existente.empresa_id !== empresaAlvo) {
        return jsonResponse(
          {
            erro:
              "Esta licença está presa a outra empresa. Fale com o suporte para " +
              "transferir este computador.",
            codigo: "empresa_divergente",
          },
          409,
        );
      }

      }

      return await liberarEmpresa(machineId, machineName, existente, empresaAlvo);
    }

    if (acao === "ativar") {
      if (existente?.bloqueada) {
        return jsonResponse({ erro: "Licença bloqueada pelo suporte." }, 403);
      }
      if (existente) {
        const expirada = new Date(existente.expira_em).getTime() <= Date.now();
        if (expirada) {
          // Reinstalar no MESMO computador não renova: precisa do pagamento.
          return jsonResponse(
            {
              erro: "A licença deste computador está vencida. Renove a mensalidade para liberar.",
              codigo: "licenca_expirada",
              expira_em: existente.expira_em,
              machine_id: machineId,
            },
            402,
          );
        }
        return jsonResponse({ ok: true, renovada: false, documento: documento(existente, machineName) });
      }

      // ---- CÓDIGO DE ATIVAÇÃO (por venda, uso único) ----
      if (codigoAtivacao.length < 8) {
        return jsonResponse(
          {
            erro: "Informe o código de ativação que acompanha a compra.",
            codigo: "codigo_obrigatorio",
          },
          400,
        );
      }

      // `machine_id` só existe depois da migração 023. Sem ela não há como
      // conferir a qual computador o código pertence — e liberar sem conferir
      // é justamente o que permitia usar o mesmo código em qualquer máquina.
      // Por isso aqui a falha é fechada (nada de ativar sem vínculo).
      const { data: codigoBruto, error: erroCodigo } = await supabase
        .from("licencas_ativacao")
        .select("codigo, empresa_id, machine_id, revogado, expira_em, usada_por")
        .eq("codigo", codigoAtivacao)
        .maybeSingle();
      if (erroCodigo && erroCodigo.code === "42703") {
        return jsonResponse(
          {
            erro:
              "A nuvem ainda não foi atualizada (falta a coluna machine_id). " +
              "Rode a migração scripts/migrations/023_codigos_ativacao_maquina.sql.",
            codigo: "migracao_pendente",
          },
          503,
        );
      }
      if (erroCodigo) throw new Error("Não foi possível conferir o código.");
      const codigoRow = codigoBruto as CodigoAtivacao | null;

      if (!codigoRow) {
        return jsonResponse(
          {
            erro: "Código de ativação inválido. Confira com o suporte.",
            codigo: "codigo_invalido",
          },
          403,
        );
      }
      if (codigoRow.revogado) {
        return jsonResponse(
          { erro: "Este código de ativação foi revogado.", codigo: "codigo_revogado" },
          403,
        );
      }
      if (codigoRow.expira_em && new Date(codigoRow.expira_em).getTime() <= Date.now()) {
        return jsonResponse(
          { erro: "Este código de ativação venceu.", codigo: "codigo_vencido" },
          403,
        );
      }
      // Todo código de ativação é emitido para UM computador. Código sem
      // vínculo (gerado antes desta regra, quando o portal gravava o ID apenas
      // como observação) ativaria qualquer máquina: é recusado.
      if (!codigoRow.machine_id) {
        return jsonResponse(
          {
            erro:
              "Este código não está vinculado a um computador. Peça ao suporte " +
              "um código novo informando o ID desta máquina.",
            codigo: "codigo_sem_maquina",
          },
          403,
        );
      }
      if (codigoRow.machine_id.toLowerCase() !== machineId) {
        return jsonResponse(
          {
            erro: "Este código foi emitido para outro computador.",
            codigo: "codigo_outra_maquina",
          },
          403,
        );
      }
      if (codigoRow.usada_por && codigoRow.usada_por !== machineId) {
        return jsonResponse(
          {
            erro: "Este código já foi usado em outro computador.",
            codigo: "codigo_ja_usado",
          },
          403,
        );
      }

      const emitida = new Date().toISOString();
      const expira = isoEmDias(DIAS_LICENCA);
      const licenseId = crypto.randomUUID();
      const empresaDaVenda = codigoRow.empresa_id || empresaId || null;

      // Consome o código ANTES de emitir a licença, de forma atômica: duas
      // máquinas com o mesmo código não passam as duas.
      if (!codigoRow.usada_por) {
        const { data: consumido, error: erroConsumo } = await supabase
          .from("licencas_ativacao")
          .update({ usada_por: machineId, usada_em: emitida })
          .eq("codigo", codigoAtivacao)
          .is("usada_por", null)
          .select("codigo");
        if (erroConsumo) throw new Error("Não foi possível consumir o código.");
        if (!consumido || consumido.length === 0) {
          return jsonResponse(
            {
              erro: "Este código já foi usado em outro computador.",
              codigo: "codigo_ja_usado",
            },
            403,
          );
        }
      }

      const { error } = await supabase.from("licencas_instalacao").insert({
        machine_id: machineId,
        machine_name: machineName,
        empresa_id: empresaDaVenda,
        license_id: licenseId,
        emitida_em: emitida,
        expira_em: expira,
      });
      if (error) throw new Error("Não foi possível registrar a licença.");

      await supabase.from("licencas_instalacao_historico").insert({
        machine_id: machineId,
        empresa_id: empresaDaVenda,
        acao: "ativacao",
        license_id: licenseId,
        emitida_em: emitida,
        expira_em: expira,
      });

      const row: LicencaRow = {
        machine_id: machineId,
        machine_name: machineName,
        empresa_id: empresaDaVenda,
        license_id: licenseId,
        emitida_em: emitida,
        expira_em: expira,
        renovacoes: 0,
        bloqueada: false,
      };
      return jsonResponse({ ok: true, renovada: false, documento: documento(row, machineName) });
    }

    if (acao === "renovar") {
      if (!existente) {
        return jsonResponse(
          { erro: "Computador sem licença. Ative a instalação primeiro.", codigo: "sem_licenca" },
          404,
        );
      }
      const renovacao = await renovarLicenca(existente, machineName);
      if (!renovacao.ok) {
        return jsonResponse(
          {
            erro: renovacao.erro,
            codigo: renovacao.codigo,
            ...(renovacao.empresaId ? { empresa_id: renovacao.empresaId } : {}),
          },
          renovacao.status,
        );
      }
      return jsonResponse({
        ok: true,
        renovada: true,
        documento: renovacao.documento,
      });
    }

    if (acao === "solicitar") {
      // 1) O suporte já liberou este computador? Entrega o código, que só
      //    funciona no `machine_id` que fez o pedido.
      const pedido = await buscarPedidoRenovacao(machineId);
      if (
        pedido?.codigo &&
        pedido.codigo_expira_em &&
        new Date(pedido.codigo_expira_em).getTime() > Date.now()
      ) {
        return jsonResponse({
          ok: true,
          status: "liberado",
          codigo: pedido.codigo,
          codigo_expira_em: pedido.codigo_expira_em,
          machine_id: machineId,
        });
      }

      // 2) Mensalidade em dia: renova na hora, sem precisar do suporte.
      if (existente) {
        const renovacao = await renovarLicenca(existente, machineName);
        if (renovacao.ok) {
          await supabase
            .from("licencas_renovacao_pedidos")
            .update({
              status: "liberado",
              atualizado_em: new Date().toISOString(),
            })
            .eq("machine_id", machineId);
          return jsonResponse({
            ok: true,
            status: "renovado",
            renovada: true,
            documento: renovacao.documento,
          });
        }
        if (renovacao.status === 403) {
          return jsonResponse(
            { erro: renovacao.erro, codigo: renovacao.codigo },
            403,
          );
        }
      }

      // 3) Sem pagamento confirmado (ou sem empresa vinculada): registra o
      //    pedido. O cliente toca no botão de novo para receber a liberação.
      const registrado = await registrarPedidoRenovacao(
        machineId,
        machineName,
        existente,
        pedido,
      );
      if (!registrado) {
        return jsonResponse(
          {
            erro:
              "Os pedidos de renovação ainda não estão habilitados na nuvem (migração 024).",
            codigo: "pedidos_indisponiveis",
          },
          503,
        );
      }
      return jsonResponse({
        ok: true,
        status: "pendente",
        pedido: registrado,
        mensagem: existente
          ? "Pedido enviado ao suporte. A liberação vale só para este computador; toque no botão de novo quando avisarem que foi liberado."
          : "Pedido enviado ao suporte. Este computador ainda não tem licença; a liberação vale só para ele.",
      });
    }

    return jsonResponse({ erro: "Ação desconhecida." }, 400);
  } catch (erro) {
    console.error("[licenca-instalacao]", erro);
    return jsonResponse(
      {
        erro: erro instanceof Error
          ? erro.message
          : "Falha ao processar a licença.",
      },
      500,
    );
  }
});
