import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../custom_app_bar.dart';
import '../models/forma_pagamento.dart';
import '../models/servico_realizado.dart';
import '../services/data_service.dart';
import '../services/pedido_impressao_service.dart';
import '../theme.dart';

/// Recebimento de um serviço (SRV), total ou PARCIAL.
///
/// Mesma ideia do recebimento parcial de um pedido: mostra o que já foi
/// recebido, deixa escolher quanto entra agora (pode ser só uma parte),
/// a forma de pagamento, quem pagou, o troco do dinheiro e quais parcelas
/// estão sendo quitadas. O que faltar continua em aberto no serviço.
class ReceberServicoPage extends StatefulWidget {
  final String servicoId;

  const ReceberServicoPage({super.key, required this.servicoId});

  @override
  State<ReceberServicoPage> createState() => _ReceberServicoPageState();
}

class _ReceberServicoPageState extends State<ReceberServicoPage> {
  final NumberFormat _moeda = NumberFormat.currency(
    locale: 'pt_BR',
    symbol: 'R\$',
  );
  final DateFormat _data = DateFormat('dd/MM/yyyy');

  final TextEditingController _valorController = TextEditingController();
  final TextEditingController _entregueController = TextEditingController();
  final TextEditingController _pagadorController = TextEditingController();

  TipoPagamento _tipo = TipoPagamento.dinheiro;
  String? _parcelaDestaque;
  bool _iniciado = false;
  bool _processando = false;

  /// Formas que fazem sentido na hora de receber (fiado é só no lançamento).
  late final List<TipoPagamento> _formas = TipoPagamento.values
      .where((t) => t != TipoPagamento.fiado)
      .toList();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_iniciado) return;
    _iniciado = true;

    final service = Provider.of<DataService>(context, listen: false);
    final servico = service.servicoRealizadoPorId(widget.servicoId);
    if (servico == null) return;
    _valorController.text = _formatarParaCampo(servico.valorPendente);
    _pagadorController.text = servico.clienteNome ?? '';
  }

  @override
  void dispose() {
    _valorController.dispose();
    _entregueController.dispose();
    _pagadorController.dispose();
    super.dispose();
  }

  String _formatarParaCampo(double valor) =>
      valor <= 0 ? '' : valor.toStringAsFixed(2).replaceAll('.', ',');

  double _lerValor(String texto) {
    var limpo = texto.trim();
    if (limpo.isEmpty) return 0;
    // "1.234,56" vira 1234.56; "50.5" continua 50.5.
    if (limpo.contains(',')) limpo = limpo.replaceAll('.', '');
    limpo = limpo.replaceAll(',', '.');
    final valor = double.tryParse(limpo);
    return valor == null || valor < 0 ? 0 : valor;
  }

  double get _valorReceber => _lerValor(_valorController.text);

  double get _valorEntregue => _lerValor(_entregueController.text);

  void _avisar(String mensagem, {Color cor = Colors.orange}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(mensagem),
        backgroundColor: cor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _selecionarParcela(ServicoRealizado servico, PagamentoPedido parcela) {
    setState(() {
      _parcelaDestaque = _parcelaDestaque == parcela.id ? null : parcela.id;
      _valorController.text = _parcelaDestaque == null
          ? _formatarParaCampo(servico.valorPendente)
          : _formatarParaCampo(parcela.valor);
    });
  }

  void _receberTudo(ServicoRealizado servico) {
    setState(() {
      _parcelaDestaque = null;
      _valorController.text = _formatarParaCampo(servico.valorPendente);
      _entregueController.clear();
    });
  }

  Future<void> _confirmar(ServicoRealizado servico) async {
    if (_processando) return;

    final valor = _valorReceber;
    final pendente = servico.valorPendente;

    if (valor <= 0.009) {
      _avisar('Informe o valor que está sendo recebido.');
      return;
    }
    if (valor > pendente + 0.01) {
      _avisar(
        'O valor não pode ser maior que o que falta receber '
        '(${_moeda.format(pendente)}).',
      );
      return;
    }
    if (_tipo == TipoPagamento.dinheiro &&
        _valorEntregue > 0 &&
        _valorEntregue < valor - 0.01) {
      _avisar('O valor entregue é menor que o valor a receber.');
      return;
    }

    setState(() => _processando = true);
    final service = Provider.of<DataService>(context, listen: false);
    final entregue = _valorEntregue;
    final usarTroco = _tipo == TipoPagamento.dinheiro && entregue > 0;

    try {
      final atualizado = await service.receberServicoValor(
        servicoId: servico.id,
        valor: valor,
        tipo: _tipo,
        nomePagador: _pagadorController.text.trim().isEmpty
            ? null
            : _pagadorController.text.trim(),
        valorEntregue: usarTroco ? entregue : null,
        troco: usarTroco ? (entregue - valor) : null,
      );
      if (!mounted) return;
      if (atualizado == null) {
        setState(() => _processando = false);
        _avisar('Serviço não encontrado.', cor: Colors.redAccent);
        return;
      }
      await _mostrarSucesso(atualizado, valor, usarTroco ? entregue - valor : 0);
    } catch (e) {
      if (!mounted) return;
      setState(() => _processando = false);
      _avisar('Não foi possível registrar o recebimento: $e',
          cor: Colors.redAccent);
    }
  }

  Future<void> _mostrarSucesso(
    ServicoRealizado servico,
    double valor,
    double troco,
  ) async {
    final imprimir = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withOpacity(0.08)),
        ),
        title: Row(
          children: [
            Icon(
              servico.totalmenteRecebido
                  ? Icons.check_circle_rounded
                  : Icons.payments_rounded,
              color: servico.totalmenteRecebido
                  ? const Color(0xFF00FF9D)
                  : Colors.orangeAccent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                servico.totalmenteRecebido
                    ? 'Serviço recebido'
                    : 'Recebimento parcial',
                style: const TextStyle(color: Colors.white, fontSize: 17),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _linhaResumo('Serviço', servico.numero),
            _linhaResumo('Recebido agora', _moeda.format(valor)),
            _linhaResumo('Forma', _tipo.nome),
            if (troco > 0.009) _linhaResumo('Troco', _moeda.format(troco)),
            const Divider(color: Colors.white12, height: 20),
            _linhaResumo(
              'Total recebido',
              _moeda.format(servico.totalRecebido),
            ),
            _linhaResumo(
              servico.valorPendente > 0.009 ? 'Continua faltando' : 'Falta',
              _moeda.format(servico.valorPendente),
              destaque: servico.valorPendente > 0.009
                  ? Colors.orangeAccent
                  : const Color(0xFF00FF9D),
            ),
            const SizedBox(height: 8),
            Text(
              servico.valorPendente > 0.009
                  ? 'O restante segue em aberto no serviço e pode ser recebido depois.'
                  : 'O serviço está quitado e passa para a aba Recebidos.',
              style: const TextStyle(
                color: Colors.white38,
                fontSize: 11,
                height: 1.35,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'COMPROVANTE',
              style: TextStyle(color: Colors.orangeAccent),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, false),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF00FF9D),
              foregroundColor: Colors.black,
            ),
            child: const Text('OK'),
          ),
        ],
      ),
    );

    if (!mounted) return;
    Navigator.pop(context, true);
    if (imprimir == true) {
      await PedidoImpressaoService.mostrarMenuImpressao(
        context,
        servico.toPedido(),
      );
    }
  }

  Widget _linhaResumo(String rotulo, String valor, {Color? destaque}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              rotulo,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          Text(
            valor,
            style: TextStyle(
              color: destaque ?? Colors.white,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppTheme.appBackground(
      child: Scaffold(
        appBar: const CustomAppBar(title: 'Receber Serviço'),
        body: Consumer<DataService>(
          builder: (context, service, _) {
            final servico = service.servicoRealizadoPorId(widget.servicoId);
            if (servico == null) {
              return const Center(
                child: Text(
                  'Serviço não encontrado.',
                  style: TextStyle(color: Colors.white54),
                ),
              );
            }

            final pendentes = servico.pagamentos
                .where((p) => !p.recebido)
                .toList()
              ..sort((a, b) {
                final da = a.dataVencimento;
                final db = b.dataVencimento;
                if (da == null && db == null) return 0;
                if (da == null) return 1;
                if (db == null) return -1;
                return da.compareTo(db);
              });

            return Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                    children: [
                      _cabecalho(servico),
                      const SizedBox(height: 12),
                      _resumo(servico),
                      const SizedBox(height: 16),
                      if (servico.servicos.isNotEmpty) ...[
                        _tituloSecao('ITENS DO SERVIÇO'),
                        const SizedBox(height: 6),
                        ..._itens(servico),
                        const SizedBox(height: 16),
                      ],
                      if (pendentes.isNotEmpty) ...[
                        _tituloSecao('PARCELAS EM ABERTO',
                            acao: Text(
                              '${pendentes.length}',
                              style: const TextStyle(
                                color: Colors.white38,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            )),
                        const SizedBox(height: 6),
                        ...pendentes.map((p) => _cardParcela(servico, p)),
                        const SizedBox(height: 16),
                      ],
                      _tituloSecao('RECEBER AGORA'),
                      const SizedBox(height: 6),
                      _campoValor(servico, pendentes),
                      const SizedBox(height: 12),
                      _tituloSecao('FORMA DE PAGAMENTO'),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _formas.map(_chipForma).toList(),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _pagadorController,
                        textCapitalization: TextCapitalization.words,
                        style: const TextStyle(color: Colors.white),
                        decoration: const InputDecoration(
                          labelText: 'Quem pagou?',
                          prefixIcon: Icon(Icons.person_outline, size: 20),
                          isDense: true,
                        ),
                      ),
                      if (_tipo == TipoPagamento.dinheiro) ...[
                        const SizedBox(height: 12),
                        _campoTroco(),
                      ],
                    ],
                  ),
                ),
                _barraConfirmar(servico),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _cabecalho(ServicoRealizado servico) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Colors.orangeAccent.withOpacity(0.14),
            Colors.blueAccent.withOpacity(0.04),
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.orangeAccent.withOpacity(0.18)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.orangeAccent.withOpacity(0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.payments_rounded,
              color: Colors.orangeAccent,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  servico.numero,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  [
                    if ((servico.clienteNome ?? '').trim().isNotEmpty)
                      servico.clienteNome!.trim(),
                    if ((servico.petNome ?? '').trim().isNotEmpty)
                      servico.petNome!.trim(),
                  ].join(' • '),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                Text(
                  'Serviço de ${_data.format(servico.dataServico)}  •  '
                  '${servico.statusParcelamento}',
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _resumo(ServicoRealizado servico) {
    final total = servico.totalGeral;
    final recebido = servico.totalRecebido;
    final falta = servico.valorPendente;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.03),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.06)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              _colunaValor('TOTAL', _moeda.format(total), Colors.white70),
              _colunaValor('RECEBIDO', _moeda.format(recebido),
                  const Color(0xFF00FF9D)),
              _colunaValor('FALTA', _moeda.format(falta),
                  falta > 0.009 ? Colors.orangeAccent : Colors.white38),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: total > 0 ? (recebido / total).clamp(0.0, 1.0) : 0.0,
              minHeight: 5,
              backgroundColor: Colors.white.withOpacity(0.12),
              valueColor: AlwaysStoppedAnimation<Color>(
                falta > 0.009 ? Colors.orangeAccent : const Color(0xFF00FF9D),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _colunaValor(String rotulo, String valor, Color cor) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            rotulo,
            style: const TextStyle(
              color: Colors.white38,
              fontSize: 9,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.8,
            ),
          ),
          Text(
            valor,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: cor,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _tituloSecao(String titulo, {Widget? acao}) {
    return Row(
      children: [
        Text(
          titulo,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 11,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.6,
          ),
        ),
        const Spacer(),
        if (acao != null) acao,
      ],
    );
  }

  List<Widget> _itens(ServicoRealizado servico) {
    return servico.servicos.map((item) {
      final valor = item.valor + item.valorAdicional;
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          children: [
            const Icon(Icons.check_circle_outline,
                size: 13, color: Colors.white24),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                item.descricao,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
            Text(
              _moeda.format(valor),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
        ),
      );
    }).toList();
  }

  Widget _cardParcela(ServicoRealizado servico, PagamentoPedido parcela) {
    final selecionada = _parcelaDestaque == parcela.id;
    final vencida = parcela.isVencida;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: selecionada
            ? Colors.orangeAccent.withOpacity(0.12)
            : Colors.white.withOpacity(0.03),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selecionada ? Colors.orangeAccent : Colors.white12,
          width: selecionada ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        onTap: _processando ? null : () => _selecionarParcela(servico, parcela),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(parcela.tipo.icone, size: 18, color: parcela.tipo.cor),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${parcela.tipo.nome}'
                      '${parcela.isParcela ? ' • ${parcela.descricaoParcela}' : ''}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      parcela.dataVencimento != null
                          ? '${vencida ? 'Venceu em' : 'Vence'} '
                              '${_data.format(parcela.dataVencimento!)}'
                          : 'Sem data de vencimento',
                      style: TextStyle(
                        color: vencida ? Colors.redAccent : Colors.white38,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                _moeda.format(parcela.valor),
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                selecionada
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 16,
                color: selecionada ? Colors.orangeAccent : Colors.white24,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _campoValor(
    ServicoRealizado servico,
    List<PagamentoPedido> pendentes,
  ) {
    final falta = servico.valorPendente;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.03),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _valorController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'^\d*[,.]?\d{0,2}')),
                  ],
                  style: const TextStyle(
                    color: Color(0xFF00FF9D),
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Valor a receber agora',
                    labelStyle: TextStyle(color: Colors.white54, fontSize: 12),
                    prefixText: 'R\$ ',
                    prefixStyle: TextStyle(
                      color: Color(0xFF00FF9D),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _processando ? null : () => _receberTudo(servico),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.orangeAccent,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                child: const Text('TUDO', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Pode ser parcial: o que faltar continua em aberto no serviço.',
            style: TextStyle(
              color: Colors.white.withOpacity(0.35),
              fontSize: 10.5,
            ),
          ),
          if (pendentes.length > 1) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < pendentes.length && i < 6; i++)
                  ActionChip(
                    label: Text(
                      'Parcela ${i + 1}: '
                      '${_moeda.format(pendentes[i].valor)}',
                      style: const TextStyle(fontSize: 10.5),
                    ),
                    onPressed: _processando
                        ? null
                        : () => _selecionarParcela(servico, pendentes[i]),
                    backgroundColor: Colors.white.withOpacity(0.05),
                    side: const BorderSide(color: Colors.white12),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              const Text(
                'Fica faltando',
                style: TextStyle(color: Colors.white38, fontSize: 11),
              ),
              const Spacer(),
              Text(
                _moeda.format((falta - _valorReceber).clamp(0.0, falta)),
                style: TextStyle(
                  color: (falta - _valorReceber).abs() < 0.01
                      ? const Color(0xFF00FF9D)
                      : Colors.orangeAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chipForma(TipoPagamento tipo) {
    final selecionada = _tipo == tipo;
    final cor = tipo.cor;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _processando ? null : () => setState(() => _tipo = tipo),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: selecionada
                ? cor.withOpacity(0.22)
                : Colors.white.withOpacity(0.04),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selecionada ? cor : Colors.white12,
              width: selecionada ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(tipo.icone, size: 18, color: selecionada ? cor : Colors.white54),
              const SizedBox(width: 6),
              Text(
                tipo.nome,
                style: TextStyle(
                  color: selecionada ? Colors.white : Colors.white70,
                  fontSize: 12.5,
                  fontWeight:
                      selecionada ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _campoTroco() {
    final troco = _valorEntregue - _valorReceber;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.03),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withOpacity(0.06)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _entregueController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'^\d*[,.]?\d{0,2}')),
              ],
              style: const TextStyle(color: Colors.white, fontSize: 15),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Valor entregue (dinheiro)',
                labelStyle: TextStyle(color: Colors.white54, fontSize: 11),
                prefixText: 'R\$ ',
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text(
                'TROCO',
                style: TextStyle(
                  color: Colors.white38,
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                _moeda.format(troco > 0 ? troco : 0),
                style: TextStyle(
                  color: troco > 0 ? Colors.cyanAccent : Colors.white38,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _barraConfirmar(ServicoRealizado servico) {
    final valor = _valorReceber;
    final falta = servico.valorPendente;
    final restante = (falta - valor).clamp(0.0, falta);
    final podeConfirmar =
        !_processando && valor > 0.009 && valor <= falta + 0.01;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        border: Border(top: BorderSide(color: Colors.white.withOpacity(0.07))),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'RECEBENDO AGORA',
                      style: TextStyle(
                        color: Colors.white38,
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.6,
                      ),
                    ),
                    Text(
                      _moeda.format(valor),
                      style: const TextStyle(
                        color: Color(0xFF00FF9D),
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Text(
                      'FICA FALTANDO',
                      style: TextStyle(
                        color: Colors.white38,
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.6,
                      ),
                    ),
                    Text(
                      _moeda.format(restante),
                      style: TextStyle(
                        color: restante > 0.009
                            ? Colors.orangeAccent
                            : Colors.white54,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: podeConfirmar ? () => _confirmar(servico) : null,
                icon: _processando
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_circle_rounded, size: 20),
                label: Text(
                  restante > 0.009
                      ? 'CONFIRMAR RECEBIMENTO PARCIAL'
                      : 'CONFIRMAR RECEBIMENTO',
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00FF9D),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
