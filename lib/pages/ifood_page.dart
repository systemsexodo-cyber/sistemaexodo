import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/ifood_pedido.dart';
import '../services/data_service.dart';
import '../services/ifood_service.dart';

/// Tela de integração com o iFood (Merchant API de Pedidos).
///
/// O app não conversa com o iFood: esta tela apenas consome o backend
/// dedicado em `backend_ifood/`, usando a URL e a `x-api-key` configuradas.
class IfoodPage extends StatefulWidget {
  const IfoodPage({super.key});

  @override
  State<IfoodPage> createState() => _IfoodPageState();
}

class _IfoodPageState extends State<IfoodPage> {
  static const Color _fundo = Color(0xFF12121A);
  static const Color _painel = Color(0xFF1B1B26);
  static const Color _borda = Color(0xFF2C2C3A);

  static const List<Map<String, String>> _filtros = [
    {'valor': 'todos', 'rotulo': 'Todos'},
    {'valor': 'pendente', 'rotulo': 'Pendentes'},
    {'valor': 'confirmado', 'rotulo': 'Confirmados'},
    {'valor': 'pronto', 'rotulo': 'Prontos'},
    {'valor': 'despachado', 'rotulo': 'Despachados'},
    {'valor': 'concluido', 'rotulo': 'Concluídos'},
    {'valor': 'cancelado', 'rotulo': 'Cancelados'},
  ];

  final NumberFormat _dinheiro = NumberFormat.currency(
    locale: 'pt_BR',
    symbol: 'R\$',
  );

  IfoodConfig _config = const IfoodConfig();
  IfoodService? _servico;
  IfoodHealth? _health;
  IfoodStatus? _status;
  List<IfoodPedido> _pedidos = const [];
  final Set<String> _emAcao = <String>{};

  String _filtro = 'todos';
  String? _erro;
  bool _carregando = false;
  bool _sincronizando = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _inicializar());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String get _empresaLocalId {
    final dataService = Provider.of<DataService>(context, listen: false);
    final id = dataService.empresaAtual?.id.trim() ?? '';
    return id.isEmpty ? 'default' : id;
  }

  Future<void> _inicializar() async {
    final config = await IfoodService.carregarConfig(_empresaLocalId);
    if (!mounted) return;
    setState(() {
      _config = config;
      _servico = config.configurado ? IfoodService(config: config) : null;
    });
    if (config.configurado) {
      await _carregarTudo();
      _iniciarAtualizacaoAutomatica();
    }
  }

  void _iniciarAtualizacaoAutomatica() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted || _carregando || _sincronizando) return;
      _carregarPedidos(silencioso: true);
    });
  }

  void _mensagem(String texto, {bool erro = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(texto),
        backgroundColor: erro ? Colors.red.shade700 : Colors.green.shade700,
      ),
    );
  }

  Future<void> _carregarTudo({bool silencioso = false}) async {
    final servico = _servico;
    if (servico == null) return;

    if (!silencioso) {
      setState(() {
        _carregando = true;
        _erro = null;
      });
    }

    IfoodHealth? health;
    IfoodStatus? status;
    var mensagemErro = '';

    try {
      health = await servico.health();
    } catch (erro) {
      mensagemErro = 'Não foi possível acessar o backend do iFood.\n$erro';
    }

    if (health != null) {
      try {
        status = await servico.status();
      } catch (erro) {
        debugPrint('>>> [iFood] Falha ao consultar status: $erro');
      }
    }

    List<IfoodPedido> pedidos = const [];
    if (health != null) {
      try {
        pedidos = await servico.listarPedidos(situacao: _filtro);
      } catch (erro) {
        mensagemErro = 'Falha ao carregar os pedidos do iFood.\n$erro';
      }
    }

    if (!mounted) return;
    setState(() {
      _health = health;
      _status = status;
      if (mensagemErro.isEmpty) {
        _pedidos = pedidos;
      }
      _erro = mensagemErro.isEmpty ? null : mensagemErro;
      _carregando = false;
    });
  }

  Future<void> _carregarPedidos({bool silencioso = false}) async {
    final servico = _servico;
    if (servico == null) return;

    if (!silencioso) {
      setState(() {
        _carregando = true;
        _erro = null;
      });
    }

    try {
      final pedidos = await servico.listarPedidos(situacao: _filtro);
      if (!mounted) return;
      setState(() {
        _pedidos = pedidos;
        _carregando = false;
        _erro = null;
      });
    } catch (erro) {
      if (!mounted) return;
      setState(() {
        _carregando = false;
        if (!silencioso) {
          _erro = 'Falha ao carregar os pedidos do iFood.\n$erro';
        }
      });
    }
  }

  Future<void> _sincronizar() async {
    final servico = _servico;
    if (servico == null || _sincronizando) return;

    setState(() => _sincronizando = true);
    try {
      final resultado = await servico.sincronizar();
      await _carregarTudo(silencioso: true);

      final itens = resultado['resultado'];
      var detalhe = '';
      if (itens is List) {
        var novos = 0;
        var atualizados = 0;
        for (final item in itens.whereType<Map>()) {
          novos += (item['pedidos_novos'] as num?)?.toInt() ?? 0;
          atualizados += (item['pedidos_atualizados'] as num?)?.toInt() ?? 0;
        }
        detalhe = ' • $novos novo(s), $atualizados atualizado(s)';
      }
      _mensagem('Sincronização concluída$detalhe.');
    } catch (erro) {
      _mensagem('Falha ao sincronizar: $erro', erro: true);
    } finally {
      if (mounted) setState(() => _sincronizando = false);
    }
  }

  Future<IfoodConfig?> _abrirConfiguracoes() async {
    final baseController = TextEditingController(
      text: _config.baseUrl.isEmpty ? 'http://127.0.0.1:8107' : _config.baseUrl,
    );
    final apiKeyController = TextEditingController(text: _config.apiKey);
    final empresaController = TextEditingController(text: _config.empresaId);
    String? erroDialogo;

    final resultado = await showDialog<IfoodConfig>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (contexto, atualizarDialogo) {
            return AlertDialog(
              backgroundColor: _painel,
              title: const Text(
                'Backend do iFood',
                style: TextStyle(color: Colors.white),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'O backend dedicado roda separado do aplicativo. '
                      'Informe a URL dele e a chave de acesso do app.',
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    _campoConfiguracao(
                      baseController,
                      'URL do backend',
                      'http://127.0.0.1:8107',
                    ),
                    const SizedBox(height: 12),
                    _campoConfiguracao(
                      apiKeyController,
                      'x-api-key',
                      'dev-key',
                    ),
                    const SizedBox(height: 12),
                    _campoConfiguracao(
                      empresaController,
                      'empresa_id no backend (opcional)',
                      'deixe vazio para todas',
                    ),
                    if (erroDialogo != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        erroDialogo!,
                        style: const TextStyle(color: Colors.redAccent),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('CANCELAR'),
                ),
                FilledButton(
                  onPressed: () {
                    final config = IfoodConfig(
                      baseUrl: baseController.text.trim(),
                      apiKey: apiKeyController.text.trim(),
                      empresaId: empresaController.text.trim(),
                    );
                    if (!config.configurado) {
                      atualizarDialogo(() {
                        erroDialogo = 'Informe a URL e a x-api-key.';
                      });
                      return;
                    }
                    Navigator.pop(dialogContext, config);
                  },
                  child: const Text('SALVAR'),
                ),
              ],
            );
          },
        );
      },
    );

    baseController.dispose();
    apiKeyController.dispose();
    empresaController.dispose();

    if (resultado == null) return null;

    setState(() {
      _config = resultado;
      _servico = IfoodService(config: resultado);
      _erro = null;
      _health = null;
      _status = null;
      _pedidos = const [];
    });

    await IfoodService.salvarConfig(_empresaLocalId, resultado);
    await _carregarTudo();
    _iniciarAtualizacaoAutomatica();
    _mensagem('Configuração do iFood salva.');

    return resultado;
  }

  Widget _campoConfiguracao(
    TextEditingController controller,
    String rotulo,
    String dica,
  ) {
    return TextField(
      controller: controller,
      style: const TextStyle(color: Colors.white),
      decoration: InputDecoration(
        labelText: rotulo,
        hintText: dica,
        labelStyle: const TextStyle(color: Colors.white60),
        hintStyle: const TextStyle(color: Colors.white30),
        enabledBorder: const OutlineInputBorder(
          borderSide: BorderSide(color: _borda),
        ),
        focusedBorder: const OutlineInputBorder(
          borderSide: BorderSide(color: Color(0xFFEA1D2C)),
        ),
      ),
    );
  }

  Future<bool> _confirmarAcao(IfoodPedido pedido, String acao) async {
    final rotulo = switch (acao) {
      'confirmar' => 'Confirmar o pedido',
      'pronto' => 'Marcar como pronto',
      'despachar' => 'Despachar o pedido',
      _ => 'Executar a ação',
    };
    final resposta = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _painel,
        title: Text(rotulo, style: const TextStyle(color: Colors.white)),
        content: Text(
          'Pedido #${pedido.numeroExibicao} — ${pedido.cliente.nome}.',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('CANCELAR'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('CONFIRMAR'),
          ),
        ],
      ),
    );
    return resposta ?? false;
  }

  Future<String?> _pedirMotivoCancelamento(IfoodPedido pedido) async {
    final controller = TextEditingController(
      text: 'Cancelado pelo Sistema Êxodo',
    );
    final motivo = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _painel,
        title: const Text(
          'Cancelar no iFood',
          style: TextStyle(color: Colors.white),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pedido #${pedido.numeroExibicao}. O cancelamento é enviado '
              'imediatamente ao iFood.',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              maxLines: 2,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                labelText: 'Motivo',
                labelStyle: TextStyle(color: Colors.white60),
                enabledBorder: OutlineInputBorder(
                  borderSide: BorderSide(color: _borda),
                ),
                focusedBorder: OutlineInputBorder(
                  borderSide: BorderSide(color: Color(0xFFEA1D2C)),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('VOLTAR'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () {
              final texto = controller.text.trim();
              Navigator.pop(
                dialogContext,
                texto.isEmpty ? 'Cancelado pelo Sistema Êxodo' : texto,
              );
            },
            child: const Text('CANCELAR PEDIDO'),
          ),
        ],
      ),
    );
    controller.dispose();
    return motivo;
  }

  Future<void> _executarAcao(IfoodPedido pedido, String acao) async {
    final servico = _servico;
    if (servico == null || _emAcao.contains(pedido.orderId)) return;

    String? motivo;
    if (acao == 'cancelar') {
      motivo = await _pedirMotivoCancelamento(pedido);
      if (motivo == null) return;
    } else {
      final confirmado = await _confirmarAcao(pedido, acao);
      if (!confirmado) return;
    }

    if (!mounted) return;
    setState(() => _emAcao.add(pedido.orderId));

    try {
      late IfoodPedido atualizado;
      switch (acao) {
        case 'confirmar':
          atualizado = await servico.confirmar(pedido.orderId);
          break;
        case 'pronto':
          atualizado = await servico.marcarPronto(pedido.orderId);
          break;
        case 'despachar':
          atualizado = await servico.despachar(pedido.orderId);
          break;
        case 'cancelar':
          atualizado = await servico.cancelar(
            pedido.orderId,
            motivo: motivo ?? 'Cancelado pelo Sistema Êxodo',
          );
          break;
        default:
          return;
      }

      await _atualizarPedidoLocal(atualizado);
      await _carregarPedidos(silencioso: true);
      _mensagem(
        'Pedido #${pedido.numeroExibicao}: ${atualizado.situacaoExibicao}.',
      );
    } catch (erro) {
      _mensagem('Falha ao atualizar o pedido no iFood: $erro', erro: true);
    } finally {
      if (mounted) setState(() => _emAcao.remove(pedido.orderId));
    }
  }

  Future<void> _atualizarPedidoLocal(IfoodPedido ifood) async {
    if (!mounted) return;
    final dataService = Provider.of<DataService>(context, listen: false);
    final index = dataService.pedidos.indexWhere((p) => p.id == ifood.idLocal);
    if (index == -1) return;

    final local = dataService.pedidos[index];
    final mesmoStatus = local.status == ifood.statusSugerido;
    final mesmaEntrega =
        local.deliveryInfo == null ||
        local.deliveryInfo!.status == ifood.statusEntrega;
    if (mesmoStatus && mesmaEntrega) return;

    final atualizado = local.copyWith(
      status: ifood.statusSugerido,
      deliveryInfo: local.deliveryInfo?.copyWith(status: ifood.statusEntrega),
    );
    await dataService.updatePedido(atualizado);
  }

  Future<void> _importarPedido(IfoodPedido pedido) async {
    final servico = _servico;
    if (servico == null || _emAcao.contains(pedido.orderId)) return;

    final dataService = Provider.of<DataService>(context, listen: false);
    if (dataService.pedidos.any((p) => p.id == pedido.idLocal)) {
      try {
        await servico.marcarImportado(pedido.orderId);
      } catch (erro) {
        debugPrint('>>> [iFood] Falha ao marcar pedido como importado: $erro');
      }
      await _carregarPedidos(silencioso: true);
      _mensagem('Este pedido do iFood já está na Central de Pedidos.');
      return;
    }

    setState(() => _emAcao.add(pedido.orderId));
    try {
      final numero = await dataService.getProximoNumeroPedidoSeguro();
      final novoPedido = pedido.paraPedido(numero: numero);
      await dataService.addPedido(novoPedido);

      try {
        await servico.marcarImportado(pedido.orderId);
      } catch (erro) {
        debugPrint('>>> [iFood] Falha ao marcar pedido como importado: $erro');
      }

      await _carregarPedidos(silencioso: true);
      _mensagem(
        'Pedido #${pedido.numeroExibicao} importado como $numero.',
      );
    } catch (erro) {
      _mensagem('Falha ao importar o pedido: $erro', erro: true);
    } finally {
      if (mounted) setState(() => _emAcao.remove(pedido.orderId));
    }
  }

  Color _corSituacao(String situacao) {
    switch (situacao) {
      case 'confirmado':
        return Colors.blue;
      case 'pronto':
        return Colors.teal;
      case 'despachado':
        return Colors.purpleAccent;
      case 'concluido':
        return Colors.green;
      case 'cancelado':
        return Colors.redAccent;
      case 'pendente':
      default:
        return Colors.orange;
    }
  }

  String _quantidade(double valor) {
    return valor == valor.roundToDouble()
        ? valor.toStringAsFixed(0)
        : valor.toStringAsFixed(1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _fundo,
      appBar: AppBar(
        backgroundColor: _painel,
        foregroundColor: Colors.white,
        title: const Text('iFood'),
        actions: [
          if (_servico != null)
            IconButton(
              tooltip: 'Sincronizar agora',
              onPressed: _sincronizando ? null : _sincronizar,
              icon: _sincronizando
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync),
            ),
          IconButton(
            tooltip: 'Configurar backend',
            onPressed: _abrirConfiguracoes,
            icon: const Icon(Icons.settings),
          ),
        ],
      ),
      body: _config.configurado
          ? _construirConteudo()
          : _construirConfiguracaoInicial(),
    );
  }

  Widget _construirConfiguracaoInicial() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  color: const Color(0xFFEA1D2C).withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.delivery_dining,
                  size: 44,
                  color: Color(0xFFEA1D2C),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Conecte o backend do iFood',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Esta tela recebe os pedidos do iFood, permite confirmar, '
                'marcar como pronto, despachar, cancelar e importar para a '
                'Central de Pedidos do Sistema Êxodo.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, height: 1.4),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _painel,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _borda),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Antes de começar:',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 8),
                    Text(
                      '1. Rode o backend dedicado (pasta backend_ifood).\n'
                      '2. Informe a URL, por exemplo http://127.0.0.1:8107.\n'
                      '3. Informe a x-api-key configurada no .env do backend.',
                      style: TextStyle(color: Colors.white70, height: 1.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFEA1D2C),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 14,
                  ),
                ),
                onPressed: _abrirConfiguracoes,
                icon: const Icon(Icons.settings),
                label: const Text('CONFIGURAR BACKEND'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _construirConteudo() {
    return RefreshIndicator(
      onRefresh: () => _carregarTudo(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          _construirBannerStatus(),
          const SizedBox(height: 14),
          _construirFiltros(),
          const SizedBox(height: 14),
          if (_erro != null) ...[
            _construirErro(),
            const SizedBox(height: 14),
          ],
          if (_carregando && _pedidos.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_pedidos.isEmpty && _erro == null)
            _construirVazio()
          else
            ..._pedidos.map(_construirCardPedido),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _construirBannerStatus() {
    final health = _health;
    final online = health?.ok == true;
    final cor = online ? Colors.greenAccent : Colors.redAccent;
    final integracoes = _status?.integracoes ?? const <IfoodIntegracaoStatus>[];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _painel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: cor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  online ? 'Backend online' : 'Backend indisponível',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (health != null && health.versao.isNotEmpty)
                Text(
                  'v${health.versao}',
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            online
                ? (health!.mock
                      ? 'Modo mock — ideal para testar sem credenciais reais.'
                      : 'Conectado ao iFood • polling '
                            '${health.pollerAtivo ? "ativo" : "parado"}.')
                : 'Confira a URL e se o backend está rodando.',
            style: const TextStyle(color: Colors.white70, height: 1.4),
          ),
          if (online && integracoes.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: integracoes.map((integracao) {
                return _chip(
                  '${integracao.empresaId} • ${integracao.ambiente}'
                  '${integracao.autoConfirmar ? " • auto-confirma" : ""}',
                  cor: Colors.white54,
                );
              }).toList(),
            ),
          ],
          if (health?.ultimoErro != null &&
              health!.ultimoErro!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Último erro do polling: ${health.ultimoErro}',
              style: const TextStyle(color: Colors.orangeAccent, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _chip(String texto, {Color cor = Colors.white70}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cor.withValues(alpha: 0.3)),
      ),
      child: Text(texto, style: TextStyle(color: cor, fontSize: 12)),
    );
  }

  Widget _construirFiltros() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: _filtros.map((filtro) {
          final valor = filtro['valor']!;
          final selecionado = _filtro == valor;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(filtro['rotulo']!),
              selected: selecionado,
              onSelected: (ativo) {
                if (!ativo || _filtro == valor) return;
                setState(() => _filtro = valor);
                _carregarPedidos();
              },
              backgroundColor: _painel,
              selectedColor: const Color(0xFFEA1D2C).withValues(alpha: 0.25),
              side: BorderSide(
                color: selecionado ? const Color(0xFFEA1D2C) : _borda,
              ),
              labelStyle: TextStyle(
                color: selecionado ? Colors.white : Colors.white60,
                fontSize: 12,
              ),
              showCheckmark: false,
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _construirErro() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.redAccent.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: Colors.redAccent, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _erro!,
              style: const TextStyle(color: Colors.redAccent, height: 1.4),
            ),
          ),
          IconButton(
            tooltip: 'Tentar novamente',
            onPressed: _carregarTudo,
            icon: const Icon(Icons.refresh, color: Colors.redAccent, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _construirVazio() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 56),
      child: Column(
        children: [
          Icon(
            Icons.receipt_long_outlined,
            size: 56,
            color: Colors.white.withValues(alpha: 0.18),
          ),
          const SizedBox(height: 14),
          const Text(
            'Nenhum pedido nesta situação.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 6),
          const Text(
            'Toque em sincronizar para buscar novidades no iFood.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white38, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _construirCardPedido(IfoodPedido pedido) {
    final cor = _corSituacao(pedido.situacao);
    final ocupado = _emAcao.contains(pedido.orderId);

    final itensResumo = pedido.itens
        .map((item) => '${_quantidade(item.quantidade)}x ${item.nome}')
        .join(' • ');
    final pagamentosResumo = pedido.pagamentos.metodos
        .map((metodo) => '${metodo.rotulo} ${_dinheiro.format(metodo.valor)}')
        .join(' • ');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: _painel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borda),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (ocupado) const LinearProgressIndicator(minHeight: 2),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _chip(pedido.situacaoExibicao, cor: cor),
                    const SizedBox(width: 8),
                    if (pedido.importado)
                      _chip('Importado', cor: Colors.greenAccent),
                    const Spacer(),
                    Text(
                      '#${pedido.numeroExibicao}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  pedido.cliente.nome,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (pedido.cliente.telefone != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    pedido.cliente.telefone!,
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ],
                if (pedido.endereco != null) ...[
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.location_on_outlined,
                        size: 15,
                        color: Colors.white38,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          pedido.endereco!.linhaUnica,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (itensResumo.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    itensResumo,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
                if (pedido.observacoes != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Obs.: ${pedido.observacoes}',
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 12,
                      height: 1.3,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _chip(
                      pedido.entrega.ehEntrega ? 'Entrega' : 'Retirada',
                      cor: Colors.white54,
                    ),
                    if (pedido.entrega.previsaoFormatada != null)
                      _chip(
                        'Previsão ${pedido.entrega.previsaoFormatada}',
                        cor: Colors.white54,
                      ),
                    _chip(
                      '${pedido.quantidadeItens} item(ns)',
                      cor: Colors.white54,
                    ),
                    _chip(
                      _dinheiro.format(pedido.totalEfetivo),
                      cor: Colors.greenAccent,
                    ),
                  ],
                ),
                if (pagamentosResumo.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Pagamento: $pagamentosResumo',
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                _construirAcoes(pedido, ocupado: ocupado),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _construirAcoes(IfoodPedido pedido, {required bool ocupado}) {
    final botoes = <Widget>[];

    if (!pedido.importado) {
      botoes.add(
        FilledButton.tonalIcon(
          onPressed: ocupado ? null : () => _importarPedido(pedido),
          icon: const Icon(Icons.add_shopping_cart, size: 18),
          label: const Text('Importar'),
        ),
      );
    }

    switch (pedido.situacao) {
      case 'pendente':
        botoes.add(
          FilledButton.icon(
            onPressed: ocupado
                ? null
                : () => _executarAcao(pedido, 'confirmar'),
            icon: const Icon(Icons.check, size: 18),
            label: const Text('Confirmar'),
          ),
        );
        break;
      case 'confirmado':
        botoes.add(
          FilledButton.icon(
            onPressed: ocupado ? null : () => _executarAcao(pedido, 'pronto'),
            icon: const Icon(Icons.restaurant, size: 18),
            label: const Text('Pronto'),
          ),
        );
        break;
      case 'pronto':
        botoes.add(
          FilledButton.icon(
            onPressed: ocupado
                ? null
                : () => _executarAcao(pedido, 'despachar'),
            icon: const Icon(Icons.delivery_dining, size: 18),
            label: const Text('Despachar'),
          ),
        );
        break;
    }

    if (pedido.situacao != 'concluido' && pedido.situacao != 'cancelado') {
      botoes.add(
        OutlinedButton.icon(
          onPressed: ocupado ? null : () => _executarAcao(pedido, 'cancelar'),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.redAccent,
            side: BorderSide(color: Colors.redAccent.withValues(alpha: 0.5)),
          ),
          icon: const Icon(Icons.close, size: 18),
          label: const Text('Cancelar'),
        ),
      );
    }

    if (botoes.isEmpty) {
      return const Text(
        'Pedido finalizado no iFood.',
        style: TextStyle(color: Colors.white38, fontSize: 12),
      );
    }

    return Wrap(spacing: 8, runSpacing: 8, children: botoes);
  }
}
