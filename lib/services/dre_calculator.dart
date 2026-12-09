import '../models/conta_pagar.dart';
import '../models/empresa.dart';
import '../models/estoque_historico.dart';
import '../models/forma_pagamento.dart';
import '../models/funcionario.dart';
import '../models/pedido.dart';
import '../models/produto.dart';
import '../models/venda_balcao.dart';
import 'data_service.dart';
import 'lucro_calculator.dart';
import 'taxa_pagamento_service.dart';
import '../utils/numeracao_venda.dart';

/// Uma linha da conciliação por forma de pagamento.
class LinhaFormaPagamento {
  final String rotulo;
  final TipoPagamento tipo;
  double bruto = 0;
  double taxa = 0;
  double aReceber = 0;
  int quantidade = 0;

  LinhaFormaPagamento({required this.rotulo, required this.tipo});

  double get liquido => bruto - taxa;

  /// Quando o dinheiro daquela forma entra na conta (regra do comércio).
  String get prazo {
    switch (tipo) {
      case TipoPagamento.dinheiro:
      case TipoPagamento.pix:
      case TipoPagamento.transferencia:
      case TipoPagamento.cashBack:
      case TipoPagamento.alimentacao:
        return 'Imediato';
      case TipoPagamento.cartaoDebito:
        return 'D+1';
      case TipoPagamento.cartaoCredito:
        return 'D+30 (1x) / parcelado';
      case TipoPagamento.mercado_pago:
        return 'D+1';
      case TipoPagamento.boleto:
      case TipoPagamento.fiado:
      case TipoPagamento.crediario:
        return 'No vencimento';
      default:
        return '—';
    }
  }
}

/// Total de uma perda/quebra do estoque no período.
class PerdaItem {
  final String produtoNome;
  final String motivo;
  final double quantidade;
  final double valor;

  const PerdaItem({
    required this.produtoNome,
    required this.motivo,
    required this.quantidade,
    required this.valor,
  });
}

/// Resultado fechado do DRE do período.
class DreResultado {
  final double receitaVendas;
  final double receitaPedidos;
  final double cmv;
  final double taxas;
  final double comissoes;
  final double perdas;
  final double despesas;
  final double despesasFixas;
  final Map<String, double> despesasPorCategoria;
  final Map<String, double> perdasPorMotivo;
  final List<LinhaFormaPagamento> formas;
  final int quantidadeVendas;
  final int quantidadePedidos;

  const DreResultado({
    required this.receitaVendas,
    required this.receitaPedidos,
    required this.cmv,
    required this.taxas,
    required this.comissoes,
    required this.perdas,
    required this.despesas,
    required this.despesasFixas,
    required this.despesasPorCategoria,
    required this.perdasPorMotivo,
    required this.formas,
    required this.quantidadeVendas,
    required this.quantidadePedidos,
  });

  double get receitaBruta => receitaVendas + receitaPedidos;
  double get lucroBruto => receitaBruta - cmv;
  double get margemBruta =>
      receitaBruta > 0 ? (lucroBruto / receitaBruta) * 100 : 0;

  /// Receita menos TODOS os custos variáveis (CMV, taxas, comissões, perdas).
  double get resultadoAntesDespesas =>
      receitaBruta - cmv - taxas - comissoes - perdas;

  double get margemContribuicao => receitaBruta > 0
      ? (resultadoAntesDespesas / receitaBruta) * 100
      : 0;

  double get lucroLiquido => resultadoAntesDespesas - despesas;
  double get margemLiquida =>
      receitaBruta > 0 ? (lucroLiquido / receitaBruta) * 100 : 0;

  /// Quanto é preciso faturar para cobrir as despesas (ponto de equilíbrio).
  double get pontoEquilibrio {
    final base = margemContribuicao;
    if (base <= 0) return 0;
    final fixas = despesasFixas > 0 ? despesasFixas : despesas;
    return fixas / (base / 100);
  }
}

class _Vencimento {
  final DateTime data;
  final double valor;
  const _Vencimento(this.data, this.valor);
}

class SemanaFluxo {
  final DateTime inicio;
  final DateTime fim;
  final double entradas;
  final double saidas;
  double saldoAcumulado = 0;

  SemanaFluxo({
    required this.inicio,
    required this.fim,
    required this.entradas,
    required this.saidas,
  });

  double get resultado => entradas - saidas;
}

class FluxoProjetado {
  final double saldoHoje;
  final List<SemanaFluxo> semanas;
  final double entradas30;
  final double saidas30;
  final double entradas60;
  final double saidas60;
  final double entradas90;
  final double saidas90;
  final double recebimentosAtrasados;
  final double pagamentosAtrasados;

  const FluxoProjetado({
    required this.saldoHoje,
    required this.semanas,
    required this.entradas30,
    required this.saidas30,
    required this.entradas60,
    required this.saidas60,
    required this.entradas90,
    required this.saidas90,
    required this.recebimentosAtrasados,
    required this.pagamentosAtrasados,
  });

  double saldoProjetado(int dias) {
    switch (dias) {
      case 30:
        return saldoHoje + entradas30 - saidas30;
      case 60:
        return saldoHoje + entradas60 - saidas60;
      default:
        return saldoHoje + entradas90 - saidas90;
    }
  }
}

class DreCalculator {
  DreCalculator._();

  static bool _noPeriodo(DateTime d, DateTime inicio, DateTime fim) =>
      !d.isBefore(inicio) && d.isBefore(fim);

  static DateTime _dia(DateTime d) => DateTime(d.year, d.month, d.day);

  static List<VendaBalcao> vendasDoPeriodo(
    DataService ds,
    DateTime inicio,
    DateTime fim,
  ) {
    return ds.vendasBalcao
        .where((v) => !v.isCancelada && _noPeriodo(v.dataVenda, inicio, fim))
        .toList();
  }

  /// Pedidos do período, sem os que são vendas do PDV (para não contar duas
  /// vezes a mesma venda).
  static List<Pedido> pedidosDoPeriodo(
    DataService ds,
    DateTime inicio,
    DateTime fim,
  ) {
    return ds.pedidos.where((p) {
      if (p.status.toLowerCase() == 'cancelado') return false;
      if (NumeracaoVenda.ehVendaPdv(p.numero)) return false;
      return _noPeriodo(p.dataPedido, inicio, fim);
    }).toList();
  }

  /// Todos os pagamentos do período (vendas sem lista de pagamentos usam a
  /// forma principal + total, como nas vendas antigas).
  static List<PagamentoPedido> pagamentosDe(
    Iterable<VendaBalcao> vendas,
    Iterable<Pedido> pedidos,
  ) {
    final lista = <PagamentoPedido>[];
    for (final v in vendas) {
      if (v.pagamentos.isEmpty) {
        if (v.valorTotal > 0) {
          lista.add(PagamentoPedido(
            id: '${v.id}-forma-principal',
            tipo: v.tipoPagamento,
            valor: v.valorTotal,
            recebido: true,
          ));
        }
      } else {
        lista.addAll(v.pagamentos.where((p) => p.valor > 0));
      }
    }
    for (final p in pedidos) {
      lista.addAll(p.pagamentos.where((pag) => pag.valor > 0));
    }
    return lista;
  }

  static Funcionario? _funcionarioPorId(DataService ds, String? id) {
    if (id == null || id.isEmpty) return null;
    for (final f in ds.funcionarios) {
      if (f.id == id) return f;
    }
    return null;
  }

  static double _comissaoDe(Funcionario? f, double base) {
    if (f == null || base <= 0) return 0;
    if (f.tipoComissao.toLowerCase().startsWith('fix')) {
      return f.valorComissao;
    }
    return base * (f.porcentagemComissao / 100.0);
  }

  static String motivoPerda(EstoqueHistorico h) {
    final m = (h.motivo ?? '').toLowerCase();
    if (h.ehQuebra || m == 'quebra') return 'Quebra';
    if (h.ehConsumoInterno || m == 'consumo_interno') return 'Consumo interno';
    if (m == 'vencimento') return 'Vencimento';
    if (m == 'perda') return 'Perda';
    return 'Outros';
  }

  static bool ehPerda(EstoqueHistorico h) {
    final m = (h.motivo ?? '').toLowerCase();
    return h.ehQuebra ||
        h.ehConsumoInterno ||
        m == 'quebra' ||
        m == 'perda' ||
        m == 'consumo_interno' ||
        m == 'vencimento';
  }

  static double _custoDaPerda(
    DataService ds,
    EstoqueHistorico h,
    Map<String, Produto?> cacheProdutos,
  ) {
    if (h.valorCusto != null && h.valorCusto! > 0) return h.valorCusto!;
    final qtd = h.quantidade.abs();
    if (qtd <= 0) return 0;
    var custoUnit = h.custoUnitario ?? 0;
    if (custoUnit <= 0) {
      final produto = cacheProdutos.putIfAbsent(
        h.produtoId,
        () => ds.getProdutoById(h.produtoId),
      );
      custoUnit = produto?.precoCusto ?? 0;
    }
    return custoUnit * qtd;
  }

  static List<PerdaItem> perdasDoPeriodo(
    DataService ds,
    DateTime inicio,
    DateTime fim,
  ) {
    final cacheProdutos = <String, Produto?>{};
    final lista = <PerdaItem>[];
    for (final h in ds.estoqueHistorico) {
      if (!_noPeriodo(h.data, inicio, fim)) continue;
      if (!ehPerda(h)) continue;
      final valor = _custoDaPerda(ds, h, cacheProdutos);
      final produto = cacheProdutos.putIfAbsent(
        h.produtoId,
        () => ds.getProdutoById(h.produtoId),
      );
      lista.add(PerdaItem(
        produtoNome: produto?.nome ?? 'Produto removido',
        motivo: motivoPerda(h),
        quantidade: h.quantidade.abs(),
        valor: valor,
      ));
    }
    lista.sort((a, b) => b.valor.compareTo(a.valor));
    return lista;
  }

  static DreResultado resumo(
    DataService ds,
    Empresa? empresa,
    DateTime inicio,
    DateTime fim,
  ) {
    final vendas = vendasDoPeriodo(ds, inicio, fim);
    final pedidos = pedidosDoPeriodo(ds, inicio, fim);

    double receitaVendas = 0;
    for (final v in vendas) {
      receitaVendas += v.valorTotal;
    }
    // Pedidos entram pelo total do pedido (regime de competência), o mesmo
    // conjunto de itens que gera o CMV abaixo.
    double receitaPedidos = 0;
    for (final p in pedidos) {
      receitaPedidos += p.totalGeral;
    }

    // CMV (custo atual cadastrado no produto)
    final cacheCusto = <String, double>{};
    double cmv = 0;
    for (final v in vendas) {
      for (final item in v.itens) {
        cmv += LucroCalculator.somaItem(ds, item, cacheCusto).custo;
      }
    }
    for (final p in pedidos) {
      for (final item in p.produtos) {
        if (item.isBonus) continue;
        final custo = ds.getProdutoById(item.id)?.precoCusto ?? 0;
        cmv += custo * item.quantidade;
      }
    }

    // Taxas de maquininha
    final pagamentos = pagamentosDe(vendas, pedidos);
    final resumoTaxas = TaxaPagamentoService.resumir(empresa, pagamentos);

    // Comissões
    double comissoes = 0;
    for (final v in vendas) {
      comissoes += _comissaoDe(
        _funcionarioPorId(ds, v.vendedorId),
        v.valorTotal,
      );
    }
    for (final p in pedidos) {
      comissoes += _comissaoDe(
        _funcionarioPorId(ds, p.vendedorId),
        p.totalGeral,
      );
    }

    // Perdas e quebras
    final perdasLista = perdasDoPeriodo(ds, inicio, fim);
    double perdas = 0;
    final perdasPorMotivo = <String, double>{};
    for (final p in perdasLista) {
      perdas += p.valor;
      perdasPorMotivo[p.motivo] = (perdasPorMotivo[p.motivo] ?? 0) + p.valor;
    }

    // Despesas pagas no período (notas de entrada ficam no CMV)
    double despesas = 0;
    double despesasFixas = 0;
    final despesasPorCategoria = <String, double>{};
    for (final c in ds.contasPagar) {
      if (c.status != StatusContaPagar.pago) continue;
      if (c.tipo == TipoContaPagar.notaEntrada) continue;
      final data = c.dataPagamento ?? c.dataVencimento;
      if (!_noPeriodo(data, inicio, fim)) continue;
      final valor = c.valorPago ?? c.valor;
      if (valor <= 0) continue;
      final categoria = (c.categoria ?? '').trim().isNotEmpty
          ? c.categoria!.trim()
          : c.tipo.nome;
      despesas += valor;
      if (c.tipo == TipoContaPagar.despesaFixa) despesasFixas += valor;
      despesasPorCategoria[categoria] =
          (despesasPorCategoria[categoria] ?? 0) + valor;
    }

    // Conciliação por forma de pagamento
    final formas = <String, LinhaFormaPagamento>{};
    for (final pag in pagamentos) {
      final chave = '${pag.tipo.name}|${pag.nomeExibicao}';
      final linha = formas.putIfAbsent(
        chave,
        () => LinhaFormaPagamento(rotulo: pag.nomeExibicao, tipo: pag.tipo),
      );
      linha.bruto += pag.valor;
      linha.quantidade++;
      linha.taxa += TaxaPagamentoService.calcularTaxa(empresa, pag);
      if (!pag.recebido) linha.aReceber += pag.valor;
    }
    final listaFormas = formas.values.toList()
      ..sort((a, b) => b.bruto.compareTo(a.bruto));

    return DreResultado(
      receitaVendas: receitaVendas,
      receitaPedidos: receitaPedidos,
      cmv: cmv,
      taxas: resumoTaxas.totalTaxas,
      comissoes: comissoes,
      perdas: perdas,
      despesas: despesas,
      despesasFixas: despesasFixas,
      despesasPorCategoria: despesasPorCategoria,
      perdasPorMotivo: perdasPorMotivo,
      formas: listaFormas,
      quantidadeVendas: vendas.length,
      quantidadePedidos: pedidos.length,
    );
  }

  static FluxoProjetado projetar(DataService ds) {
    final hoje = _dia(DateTime.now());

    double saldoHoje = 0;
    final abertura = ds.aberturaCaixaAtual;
    if (abertura != null) {
      saldoHoje = ds.calcularSaldoDoCaixa(abertura);
    } else if (ds.fechamentosCaixa.isNotEmpty) {
      var ultimo = ds.fechamentosCaixa.first;
      for (final f in ds.fechamentosCaixa) {
        if (f.dataFechamento.isAfter(ultimo.dataFechamento)) ultimo = f;
      }
      saldoHoje = ultimo.valorReal;
    }

    final recebimentos = <_Vencimento>[];
    for (final v in ds.vendasBalcao) {
      if (v.isCancelada) continue;
      for (final p in v.pagamentos) {
        if (p.recebido) continue;
        if (p.dataVencimento == null) continue;
        recebimentos.add(_Vencimento(p.dataVencimento!, p.valor));
      }
    }
    for (final p in ds.pedidos) {
      if (p.status.toLowerCase() == 'cancelado') continue;
      // Pedido que já é venda do PDV não entra de novo (a venda está acima).
      if (NumeracaoVenda.ehVendaPdv(p.numero)) continue;
      for (final pag in p.pagamentos) {
        if (pag.recebido) continue;
        if (pag.dataVencimento == null) continue;
        recebimentos.add(_Vencimento(pag.dataVencimento!, pag.valor));
      }
    }

    final saidas = <_Vencimento>[];
    for (final c in ds.contasPagar) {
      if (c.status == StatusContaPagar.pago ||
          c.status == StatusContaPagar.cancelado) {
        continue;
      }
      final valor = c.valorPendente;
      if (valor <= 0) continue;
      saidas.add(_Vencimento(c.dataVencimento, valor));
    }

    double soma(List<_Vencimento> lista, int limiteDias,
        {bool atrasados = false}) {
      final limite = hoje.add(Duration(days: limiteDias));
      double total = 0;
      for (final item in lista) {
        final d = _dia(item.data);
        if (atrasados) {
          if (d.isBefore(hoje)) total += item.valor;
        } else if (!d.isAfter(limite)) {
          total += item.valor;
        }
      }
      return total;
    }

    final semanas = <SemanaFluxo>[];
    for (var i = 0; i < 13; i++) {
      final inicio = hoje.add(Duration(days: 7 * i));
      final fim = inicio.add(const Duration(days: 6));
      final limite = fim.add(const Duration(days: 1));
      double entradas = 0;
      double saidasSemana = 0;
      for (final r in recebimentos) {
        final d = _dia(r.data);
        if (i == 0
            ? d.isBefore(limite)
            : (!d.isBefore(inicio) && d.isBefore(limite))) {
          entradas += r.valor;
        }
      }
      for (final s in saidas) {
        final d = _dia(s.data);
        if (i == 0
            ? d.isBefore(limite)
            : (!d.isBefore(inicio) && d.isBefore(limite))) {
          saidasSemana += s.valor;
        }
      }
      semanas.add(SemanaFluxo(
        inicio: inicio,
        fim: fim,
        entradas: entradas,
        saidas: saidasSemana,
      ));
    }

    double acumulado = saldoHoje;
    for (final semana in semanas) {
      acumulado += semana.resultado;
      semana.saldoAcumulado = acumulado;
    }

    return FluxoProjetado(
      saldoHoje: saldoHoje,
      semanas: semanas,
      entradas30: soma(recebimentos, 30),
      saidas30: soma(saidas, 30),
      entradas60: soma(recebimentos, 60),
      saidas60: soma(saidas, 60),
      entradas90: soma(recebimentos, 90),
      saidas90: soma(saidas, 90),
      recebimentosAtrasados: soma(recebimentos, 0, atrasados: true),
      pagamentosAtrasados: soma(saidas, 0, atrasados: true),
    );
  }
}
