import 'dart:convert';
import 'package:flutter/material.dart';

import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../services/data_service.dart';
import '../services/auth_service.dart';
import '../services/permission_service.dart';
import '../models/permissao.dart';
import '../models/usuario.dart';
import '../theme.dart';
import '../models/conta_pagar.dart';
import '../models/forma_pagamento.dart';
import '../models/nfce.dart';
import '../models/lote_produto.dart';
import '../services/taxa_pagamento_service.dart';
import '../widgets/sync_status_widget.dart';
import '../widgets/horarios_pico_card.dart';
import '../services/excel_export_service.dart';
import '../services/lucro_calculator.dart';
import '../services/garcom_service.dart';
import '../utils/horarios_pico.dart';
import 'relatorio_lucro_page.dart';
import '../services/dre_calculator.dart';
import '../services/dashboard_export_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'html_helper_stub.dart' if (dart.library.html) 'html_helper_web.dart'
    as html_helper;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';


/// Período INDEPENDENTE de um card do Dashboard, com data e hora.
///
/// Cada card que aceita filtro próprio guarda aqui o seu intervalo; os cards
/// sem filtro (ou com "Global" escolhido) continuam seguindo o período do topo
/// da tela. O fim é EXCLUSIVO, como nos demais cálculos do dashboard.
class _PeriodoCard {
  const _PeriodoCard(
    this.rotulo,
    this.inicio,
    this.fim, {
    this.preset = '',
  });

  final String rotulo;
  final DateTime inicio;
  final DateTime fim;
  final String preset;

  static final DateFormat _data = DateFormat('dd/MM/yyyy');
  static final DateFormat _hora = DateFormat('HH:mm');
  static const List<String> _meses = [
    'JANEIRO', 'FEVEREIRO', 'MARÇO', 'ABRIL', 'MAIO', 'JUNHO',
    'JULHO', 'AGOSTO', 'SETEMBRO', 'OUTUBRO', 'NOVEMBRO', 'DEZEMBRO',
  ];

  factory _PeriodoCard.hoje() {
    final agora = DateTime.now();
    final inicio = DateTime(agora.year, agora.month, agora.day);
    return _PeriodoCard(
      'Hoje - ${_data.format(inicio)}',
      inicio,
      inicio.add(const Duration(days: 1)),
      preset: 'hoje',
    );
  }

  factory _PeriodoCard.ultimos7() {
    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);
    final inicio = hoje.subtract(const Duration(days: 6));
    return _PeriodoCard(
      '${_data.format(inicio)} a ${_data.format(hoje)}',
      inicio,
      hoje.add(const Duration(days: 1)),
      preset: '7d',
    );
  }

  factory _PeriodoCard.mes() {
    final agora = DateTime.now();
    final inicio = DateTime(agora.year, agora.month, 1);
    return _PeriodoCard(
      '${_meses[inicio.month - 1]} ${inicio.year}',
      inicio,
      DateTime(agora.year, agora.month + 1, 1),
      preset: 'mes',
    );
  }

  /// Intervalo escolhido à mão; [fim] já vem exclusivo (hora final + 1 min).
  factory _PeriodoCard.personalizado(DateTime inicio, DateTime fim) {
    final ultimo = fim.subtract(const Duration(minutes: 1));
    final mesmoDia = _data.format(inicio) == _data.format(ultimo);
    final rotulo = mesmoDia
        ? '${_data.format(inicio)} ${_hora.format(inicio)} às ${_hora.format(ultimo)}'
        : '${_data.format(inicio)} ${_hora.format(inicio)} a '
            '${_data.format(ultimo)} ${_hora.format(ultimo)}';
    return _PeriodoCard(rotulo, inicio, fim, preset: 'personalizado');
  }
}

class DashboardPage extends StatefulWidget {
  final bool showAppBar;
  
  const DashboardPage({super.key, this.showAppBar = true});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  String _periodoSelecionado = 'mês'; // 'hoje', 'semana', 'mês', 'personalizado'
  DateTime? _dataInicioCustomizada;
  DateTime? _dataFimCustomizada;
  /// Filtro de data e hora INDEPENDENTE de cada card, por chave (ex.:
  /// 'lucro', 'pico', 'compras'). Sem entrada aqui, o card segue o período
  /// escolhido no topo da tela.
  final Map<String, _PeriodoCard> _periodosCards = {};

  /// Cards que, sem filtro próprio, olham só o dia de hoje.
  static const Set<String> _cardsDoDia = {'resumo_dia', 'compras_dia'};

  /// Cards que, sem filtro próprio, seguem o período gerencial (bloco do DRE).
  static const Set<String> _cardsGerenciais = {'dre', 'formas', 'perdas'};

  /// No card de horários de pico: ver o pico pelo dinheiro (padrão) ou pela
  /// quantidade de vendas. São leituras diferentes de propósito.
  bool _picoPorQuantidade = false;

  /// Evita disparar o PDF do DRE duas vezes enquanto gera.
  bool _gerandoPdfDre = false;

  /// Período do bloco gerencial (DRE, formas de pagamento e perdas), no mesmo
  /// padrão do Relatório de Lucro: Hoje • 7 dias • Mês • Personalizado.
  String _periodoGerencial = 'mes';
  DateTime? _gerencialInicio;
  DateTime? _gerencialFim;

  DateTime get _inicioGerencial {
    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);
    switch (_periodoGerencial) {
      case 'hoje':
        return hoje;
      case '7d':
        return hoje.subtract(const Duration(days: 6));
      case 'personalizado':
        return _gerencialInicio ?? DateTime(agora.year, agora.month, 1);
      default: // mes
        return DateTime(agora.year, agora.month, 1);
    }
  }

  /// Data final EXCLUSIVA do período gerencial.
  DateTime get _fimGerencial {
    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);
    if (_periodoGerencial == 'personalizado' && _gerencialFim != null) {
      final fim = _gerencialFim!;
      return DateTime(fim.year, fim.month, fim.day).add(const Duration(days: 1));
    }
    return hoje.add(const Duration(days: 1));
  }

  String get _tituloPeriodoGerencial {
    final formato = DateFormat('dd/MM/yyyy');
    switch (_periodoGerencial) {
      case 'hoje':
        return 'Hoje - ${formato.format(_inicioGerencial)}';
      case '7d':
        return 'Últimos 7 dias até ${formato.format(_fimGerencial.subtract(const Duration(days: 1)))}';
      case 'personalizado':
        final fim = _fimGerencial.subtract(const Duration(days: 1));
        return '${formato.format(_inicioGerencial)} a ${formato.format(fim)}';
      default:
        return '${DateFormat('MMMM/yyyy').format(DateTime.now())}';
    }
  }

  Future<void> _selecionarPeriodoGerencial() async {
    final agora = DateTime.now();
    final inicioPadrao = _gerencialInicio ?? DateTime(agora.year, agora.month, 1);
    final inicio = await showDatePicker(
      context: context,
      initialDate: inicioPadrao,
      firstDate: DateTime(2020),
      lastDate: agora,
      helpText: 'Data inicial',
    );
    if (inicio == null || !mounted) return;
    final fim = await showDatePicker(
      context: context,
      initialDate: _gerencialFim ?? agora,
      firstDate: inicio,
      lastDate: agora,
      helpText: 'Data final',
    );
    if (fim == null || !mounted) return;
    setState(() {
      _gerencialInicio = inicio;
      _gerencialFim = fim;
      _periodoGerencial = 'personalizado';
    });
  }

  Widget _chipPeriodoGerencial(String valor, String rotulo) {
    final ativo = _periodoGerencial == valor;
    return ChoiceChip(
      label: Text(rotulo),
      selected: ativo,
      onSelected: (_) => setState(() => _periodoGerencial = valor),
      labelStyle: TextStyle(
        fontSize: 12,
        color: ativo ? Colors.black : Colors.white70,
        fontWeight: ativo ? FontWeight.bold : FontWeight.normal,
      ),
      selectedColor: Colors.greenAccent,
      backgroundColor: Colors.white10,
      side: BorderSide(color: ativo ? Colors.greenAccent : Colors.white24),
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _buildFiltroGerencial() {
    final formato = DateFormat('dd/MM/yyyy');
    final personalizadoAtivo = _periodoGerencial == 'personalizado';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withOpacity(0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.filter_alt, size: 16, color: Colors.white54),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'PERÍODO PADRÃO DO DRE, PAGAMENTOS E PERDAS',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: Colors.white.withOpacity(0.55),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Padrão: $_tituloPeriodoGerencial — cada card pode ter o seu próprio filtro.',
            style: const TextStyle(fontSize: 11, color: Colors.white54),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chipPeriodoGerencial('hoje', 'Hoje'),
              _chipPeriodoGerencial('7d', '7 dias'),
              _chipPeriodoGerencial('mes', 'Mês'),
              ActionChip(
                label: const Text('Personalizado'),
                avatar: const Icon(Icons.date_range, size: 16),
                backgroundColor:
                    personalizadoAtivo ? Colors.greenAccent : Colors.white10,
                labelStyle: TextStyle(
                  fontSize: 12,
                  color: personalizadoAtivo ? Colors.black : Colors.white70,
                  fontWeight:
                      personalizadoAtivo ? FontWeight.bold : FontWeight.normal,
                ),
                side: BorderSide(
                    color: personalizadoAtivo
                        ? Colors.greenAccent
                        : Colors.white24),
                onPressed: _selecionarPeriodoGerencial,
              ),
            ],
          ),
          if (_gerencialInicio != null && _gerencialFim != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${formato.format(_gerencialInicio!)} a ${formato.format(_gerencialFim!)}',
                style: const TextStyle(fontSize: 11, color: Colors.white54),
              ),
            ),
        ],
      ),
    );
  }

  DateTime _getInicioPeriodo() {
    final agora = DateTime.now();
    switch (_periodoSelecionado) {
      case 'hoje':
        return DateTime(agora.year, agora.month, agora.day);
      case 'semana':
        final diasDaSemana = agora.weekday - 1; // 0 = segunda-feira
        return DateTime(agora.year, agora.month, agora.day).subtract(Duration(days: diasDaSemana));
      case 'mês':
        return DateTime(agora.year, agora.month, 1);
      case 'personalizado':
        return _dataInicioCustomizada ?? DateTime(agora.year, agora.month, 1);
      default:
        return DateTime(agora.year, agora.month, 1);
    }
  }

  DateTime _getFimPeriodo() {
    final agora = DateTime.now();
    switch (_periodoSelecionado) {
      case 'hoje':
        return DateTime(agora.year, agora.month, agora.day).add(const Duration(days: 1));
      case 'semana':
        final diasDaSemana = agora.weekday - 1;
        final inicioSemana = DateTime(agora.year, agora.month, agora.day).subtract(Duration(days: diasDaSemana));
        return inicioSemana.add(const Duration(days: 7));
      case 'mês':
        return DateTime(agora.year, agora.month + 1, 1);
      case 'personalizado':
        return _dataFimCustomizada ?? DateTime(agora.year, agora.month + 1, 1);
      default:
        return DateTime(agora.year, agora.month + 1, 1);
    }
  }

  String _getTituloPeriodo() {
    final formato = DateFormat('dd/MM/yyyy');
    final inicio = _getInicioPeriodo();
    final fim = _getFimPeriodo().subtract(const Duration(days: 1));
    
    switch (_periodoSelecionado) {
      case 'hoje':
        return 'Hoje - ${formato.format(inicio)}';
      case 'semana':
        return '${formato.format(inicio)} - ${formato.format(fim)}';
      case 'mês':
        final meses = ['JANEIRO', 'FEVEREIRO', 'MARÇO', 'ABRIL', 'MAIO', 'JUNHO', 
                      'JULHO', 'AGOSTO', 'SETEMBRO', 'OUTUBRO', 'NOVEMBRO', 'DEZEMBRO'];
        return '${meses[inicio.month - 1]} ${inicio.year}';
      case 'personalizado':
        return '${formato.format(inicio)} - ${formato.format(fim)}';
      default:
        return 'Período';
    }
  }

  DateTime _inicioCard(String chave) {
    final periodo = _periodosCards[chave];
    if (periodo != null) return periodo.inicio;
    if (_cardsDoDia.contains(chave)) {
      final agora = DateTime.now();
      return DateTime(agora.year, agora.month, agora.day);
    }
    if (_cardsGerenciais.contains(chave)) return _inicioGerencial;
    return _getInicioPeriodo();
  }

  DateTime _fimCard(String chave) {
    final periodo = _periodosCards[chave];
    if (periodo != null) return periodo.fim;
    if (_cardsDoDia.contains(chave)) {
      final agora = DateTime.now();
      return DateTime(agora.year, agora.month, agora.day + 1);
    }
    if (_cardsGerenciais.contains(chave)) return _fimGerencial;
    return _getFimPeriodo();
  }

  String _tituloCard(String chave) {
    final periodo = _periodosCards[chave];
    if (periodo != null) return periodo.rotulo;
    if (_cardsDoDia.contains(chave)) {
      return 'Hoje - ${DateFormat('dd/MM/yyyy').format(_inicioCard(chave))}';
    }
    if (_cardsGerenciais.contains(chave)) return _tituloPeriodoGerencial;
    return _getTituloPeriodo();
  }

  String _labelCard(String chave) {
    final periodo = _periodosCards[chave];
    if (periodo != null) return 'no período ${periodo.rotulo}';
    return _getLabelPeriodo(_periodoSelecionado);
  }

  /// Ícone de filtro de data/hora no cabeçalho do card. Fica âmbar quando o
  /// card tem período próprio, para dar o sinal de que ele difere dos outros.
  Widget _filtroCardAcao(String chave) {
    final periodo = _periodosCards[chave];
    return IconButton(
      tooltip: periodo == null
          ? 'Filtrar data e hora deste card'
          : 'Período do card: ${periodo.rotulo} (clique para alterar)',
      iconSize: 18,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      color: periodo == null ? Colors.white70 : Colors.amberAccent,
      icon: Icon(periodo == null ? Icons.event : Icons.event_available),
      onPressed: () => _abrirFiltroCard(chave),
    );
  }

  /// Diálogo de DATA e HORA do card. "Global" remove o filtro do card e volta
  /// a seguir o período escolhido no topo do Dashboard.
  Future<void> _abrirFiltroCard(String chave) async {
    final atual = _periodosCards[chave];
    var preset = atual?.preset ?? 'global';
    var inicio = atual?.inicio ?? _inicioCard(chave);
    var fim = atual?.fim ?? _fimCard(chave);
    final formatoData = DateFormat('dd/MM/yyyy');
    final formatoHora = DateFormat('HH:mm');

    String rotuloPreview() {
      if (preset == 'global') {
        return 'Segue o período selecionado no topo do Dashboard.';
      }
      final p = preset == 'hoje'
          ? _PeriodoCard.hoje()
          : preset == '7d'
              ? _PeriodoCard.ultimos7()
              : preset == 'mes'
                  ? _PeriodoCard.mes()
                  : _PeriodoCard.personalizado(inicio, fim);
      return 'Período deste card: ${p.rotulo}';
    }

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> escolherDataHora(bool ehInicio) async {
            final base =
                ehInicio ? inicio : fim.subtract(const Duration(minutes: 1));
            final data = await showDatePicker(
              context: dialogContext,
              initialDate: base,
              firstDate: DateTime(2020),
              lastDate: DateTime.now().add(const Duration(days: 1)),
              helpText: ehInicio ? 'Data inicial' : 'Data final',
            );
            if (data == null) return;
            final horario = await showTimePicker(
              context: dialogContext,
              initialTime: TimeOfDay.fromDateTime(base),
              helpText: ehInicio ? 'Hora inicial' : 'Hora final',
            );
            if (horario == null) return;
            setDialogState(() {
              final escolhido = DateTime(data.year, data.month, data.day,
                  horario.hour, horario.minute);
              if (ehInicio) {
                inicio = escolhido;
                if (!fim.isAfter(inicio)) {
                  fim = inicio.add(const Duration(days: 1));
                }
              } else {
                fim = escolhido.add(const Duration(minutes: 1));
                if (!fim.isAfter(inicio)) {
                  inicio = fim.subtract(const Duration(days: 1));
                }
              }
            });
          }

          Widget chip(String valor, String rotulo) {
            final ativo = preset == valor;
            return ChoiceChip(
              label: Text(rotulo),
              selected: ativo,
              onSelected: (_) => setDialogState(() => preset = valor),
              labelStyle: TextStyle(
                fontSize: 12,
                color: ativo ? Colors.black : Colors.white70,
                fontWeight: ativo ? FontWeight.bold : FontWeight.normal,
              ),
              selectedColor: Colors.greenAccent,
              backgroundColor: Colors.white10,
              side: BorderSide(
                  color: ativo ? Colors.greenAccent : Colors.white24),
              visualDensity: VisualDensity.compact,
            );
          }

          Widget seletorDataHora(String rotulo, DateTime valor, bool ehInicio) {
            return InkWell(
              onTap: () => escolherDataHora(ehInicio),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white10,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white24),
                ),
                child: Row(
                  children: [
                    Icon(ehInicio ? Icons.play_arrow : Icons.stop,
                        size: 16, color: Colors.blue),
                    const SizedBox(width: 8),
                    Text(rotulo,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12)),
                    const Spacer(),
                    Text(
                      '${formatoData.format(valor)}  ${formatoHora.format(valor)}',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 6),
                    const Icon(Icons.edit, size: 14, color: Colors.white38),
                  ],
                ),
              ),
            );
          }

          return AlertDialog(
            backgroundColor: const Color(0xFF1E1E2E),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Text(
              'Filtro de data e hora',
              style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 18),
            ),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Só este card muda. Os outros seguem o período do topo do Dashboard.',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        chip('global', 'Global'),
                        chip('hoje', 'Hoje'),
                        chip('7d', '7 dias'),
                        chip('mes', 'Mês'),
                        chip('personalizado', 'Personalizado'),
                      ],
                    ),
                    if (preset == 'personalizado') ...[
                      const SizedBox(height: 16),
                      seletorDataHora('Início', inicio, true),
                      const SizedBox(height: 10),
                      seletorDataHora(
                          'Fim', fim.subtract(const Duration(minutes: 1)), false),
                    ],
                    const SizedBox(height: 12),
                    Text(
                      rotuloPreview(),
                      style:
                          const TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancelar',
                    style: TextStyle(color: Colors.white54)),
              ),
              ElevatedButton(
                onPressed: () {
                  setState(() {
                    if (preset == 'global') {
                      _periodosCards.remove(chave);
                    } else if (preset == 'hoje') {
                      _periodosCards[chave] = _PeriodoCard.hoje();
                    } else if (preset == '7d') {
                      _periodosCards[chave] = _PeriodoCard.ultimos7();
                    } else if (preset == 'mes') {
                      _periodosCards[chave] = _PeriodoCard.mes();
                    } else {
                      _periodosCards[chave] =
                          _PeriodoCard.personalizado(inicio, fim);
                    }
                  });
                  Navigator.pop(dialogContext);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Aplicar'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authService = Provider.of<AuthService>(context);
    final usuarioAtual = authService.usuarioAtual;
    final permissionService = PermissionService();
    
    // Verificar se o usuário tem permissão para visualizar dashboard
    final podeVisualizar = usuarioAtual != null && 
        (usuarioAtual.tipo == TipoUsuario.administrador ||
         permissionService.temPermissao(usuarioAtual, TipoPermissao.dashboardVisualizar));

    // Permissão para ver TOTAIS de vendas/faturamento (dashboard.ver_totais).
    // Operador/funcionário sem ela não vê valores financeiros no dashboard.
    final podeVerTotais = permissionService.podeVerTotais(usuarioAtual);
    
    if (!podeVisualizar) {
      return AppTheme.appBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: widget.showAppBar
              ? AppBar(
                  title: const Text('Dashboard'),
                  backgroundColor: Colors.transparent,
                  elevation: 0,
                )
              : null,
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.lock_outline,
                    size: 80,
                    color: Colors.red.shade300,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Acesso Restrito',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Apenas administradores podem visualizar o dashboard e informações financeiras.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    
    final body = Consumer<DataService>(
          builder: (context, dataService, _) {
            final agora = DateTime.now();
            final inicioDia = DateTime(agora.year, agora.month, agora.day);
            final fimDia = inicioDia.add(const Duration(days: 1));

            // Cada card usa o SEU período (data e hora). Sem filtro próprio,
            // cai no período escolhido no topo da tela.
            final statsPeriodo = _calcularEstatisticasMes(
                dataService, _inicioCard('resumo_periodo'), _fimCard('resumo_periodo'));
            final statsDia = _calcularEstatisticasDia(
                dataService, _inicioCard('resumo_dia'), _fimCard('resumo_dia'));
            final statsCaixa = _calcularEstatisticasCaixa(dataService);
            final topProdutos = _calcularTopProdutos(
                dataService, _inicioCard('top_produtos'), _fimCard('top_produtos'));
            final topServicos = _calcularTopServicos(
                dataService, _inicioCard('top_servicos'), _fimCard('top_servicos'));
            final pedidosPendentes = _calcularPedidosPendentes(dataService);
            final contasPagar = _calcularContasPagar(dataService);
            final lotesValidadeCritica =
              dataService.lotesComValidadeCritica(dias: 30);
            final receitasDespesas = _calcularReceitasDespesas(
                dataService, _inicioCard('receitas'), _fimCard('receitas'));
            final statsTaxas = _calcularEstatisticasMes(
                dataService, _inicioCard('taxas'), _fimCard('taxas'));
            // Horários que mais vendem (pico). Quem não pode ver totais olha
            // por quantidade — a informação continua útil sem expor valores.
            final horariosPico = calcularHorariosDePico(
              _movimentosDoPeriodo(
                  dataService, _inicioCard('pico'), _fimCard('pico')),
              metrica: (podeVerTotais && !_picoPorQuantidade)
                  ? MetricaPico.valor
                  : MetricaPico.quantidade,
            );
            final statsFiscalPeriodo = _calcularEstatisticasFiscal(
                dataService, _inicioCard('fiscal'), _fimCard('fiscal'));
            final statsFiscalDia = _calcularEstatisticasFiscal(dataService, inicioDia, fimDia);

            final statsComprasCard = _calcularEstatisticasCompras(
                dataService, _inicioCard('compras'), _fimCard('compras'));
            final statsComprasDia = _calcularEstatisticasCompras(
                dataService, _inicioCard('compras_dia'), _fimCard('compras_dia'));

            // Lucro / DRE: receita - custo das mercadorias vendidas no período
            final vendasLucro = LucroCalculator.vendasDoPeriodo(
                dataService, _inicioCard('lucro'), _fimCard('lucro'));
            final totaisLucro = LucroCalculator.totais(dataService, vendasLucro);

            // DRE fechado, conciliação por forma de pagamento e perdas — cada
            // um com o período do próprio card.
            final drePeriodo = DreCalculator.resumo(
              dataService,
              authService.empresaAtual,
              _inicioCard('dre'),
              _fimCard('dre'),
            );
            final dreFormas = DreCalculator.resumo(
              dataService,
              authService.empresaAtual,
              _inicioCard('formas'),
              _fimCard('formas'),
            );
            final drePerdas = DreCalculator.resumo(
              dataService,
              authService.empresaAtual,
              _inicioCard('perdas'),
              _fimCard('perdas'),
            );
            final fluxoProjetado = DreCalculator.projetar(dataService);
            final perdasPeriodo = DreCalculator.perdasDoPeriodo(
              dataService,
              _inicioCard('perdas'),
              _fimCard('perdas'),
            );

            // Garçons: total vendido e comissões no período
            final rankingGarcons = GarcomService.rankingGarcons(
              funcionarios: dataService.funcionarios,
              vendas: dataService.vendasBalcao,
              pedidos: dataService.pedidos,
              inicio: _inicioCard('garcons'),
              fim: _fimCard('garcons'),
            );

            return SingleChildScrollView(
              scrollDirection: Axis.vertical,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Alerta de Inventário de Fim de Ano (Proativo)
                  if (DateTime.now().month == 12 && DateTime.now().day >= 31 || (DateTime.now().month == 1 && DateTime.now().day <= 5))
                    _buildInventoryAlert(),
                  
                  // Filtro de Data
                  _buildFiltroData(),
                  const SizedBox(height: 16),
                  
                  // Gráfico de Receitas vs Despesas
                  if (podeVerTotais)
                    _buildCardGraficoReceitas(receitasDespesas, chave: 'receitas'),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Resumo do Dia
                  if (podeVerTotais)
                    _buildCardResumo(
                      'Resumo do Dia',
                      statsDia,
                      Colors.blue,
                      Icons.today,
                      chave: 'resumo_dia',
                    ),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Resumo do Período Selecionado
                  if (podeVerTotais)
                    _buildCardResumo(
                      _periodoSelecionado == 'hoje' ? 'Resumo do Dia' : 
                      _periodoSelecionado == 'semana' ? 'Resumo da Semana' :
                      _periodoSelecionado == 'mês' ? 'Resumo do Mês' : 'Resumo do Período',
                      statsPeriodo,
                      Colors.purple,
                      Icons.calendar_month,
                      chave: 'resumo_periodo',
                    ),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Taxas de maquininha pagas no período
                  if (podeVerTotais)
                    _buildCardTaxasPagamento(
                      _calcularTaxasPagamento(dataService,
                          _inicioCard('taxas'), _fimCard('taxas')),
                      statsTaxas,
                      chave: 'taxas',
                    ),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Horários que mais vendem (horário de pico)
                  HorariosPicoCard(
                    resumo: horariosPico,
                    podeVerTotais: podeVerTotais,
                    rotuloPeriodo: _labelCard('pico'),
                    onTrocarMetrica: podeVerTotais
                        ? () => setState(
                            () => _picoPorQuantidade = !_picoPorQuantidade)
                        : null,
                    filtro: podeVerTotais ? _filtroCardAcao('pico') : null,
                    acao: podeVerTotais
                        ? _acoesExportacao(() {
                            final moeda = NumberFormat.currency(
                                locale: 'pt_BR', symbol: 'R\$');
                            return DashRelatorio(
                              titulo:
                                  'Horários que mais vendem ${_labelCard('pico')}',
                              subtitulo:
                                  'Pico ${horariosPico.rotuloJanela} • '
                                  '${_picoPorQuantidade ? 'por quantidade' : 'por valor'}',
                              secoes: [
                                DashSecao('Resumo', ['Indicador', 'Valor'], [
                                  [
                                    'Total do período',
                                    _picoPorQuantidade
                                        ? '${horariosPico.quantidade} venda(s)'
                                        : moeda.format(horariosPico.total)
                                  ],
                                  ['Janela de pico', horariosPico.rotuloJanela],
                                  [
                                    '% na janela de pico',
                                    '${(horariosPico.parteNaJanela * 100).toStringAsFixed(0)}%'
                                  ],
                                ]),
                                DashSecao(
                                  'Por hora',
                                  ['Hora', 'Valor', 'Vendas'],
                                  [
                                    for (final h in horariosPico.porHora)
                                      [
                                        h.rotulo,
                                        moeda.format(h.total),
                                        h.quantidade.toString(),
                                      ],
                                  ],
                                ),
                                DashSecao(
                                  'Por dia da semana',
                                  ['Dia', 'Valor', 'Vendas'],
                                  [
                                    for (final d in horariosPico.porDia)
                                      [
                                        d.nome,
                                        moeda.format(d.total),
                                        d.quantidade.toString(),
                                      ],
                                  ],
                                ),
                              ],
                            );
                          })
                        : null,
                  ),
                  const SizedBox(height: 16),

                  // Vendas Fiscais (NFC-e & NF-e)
                  if (podeVerTotais)
                    _buildCardVendasFiscais(statsFiscalPeriodo, statsFiscalDia,
                        chave: 'fiscal'),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Compras / Notas de Entrada
                  if (podeVerTotais)
                    _buildCardCompras(statsComprasCard, chave: 'compras'),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Lucro / DRE do período (receita vs custo dos produtos vendidos)
                  if (podeVerTotais)
                    _buildCardLucroDre(totaisLucro, chave: 'lucro'),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // DRE fechado (lucro líquido), fluxo projetado, conciliação
                  // por forma de pagamento e perdas consolidadas.
                  if (podeVerTotais) ...[
                    _buildFiltroGerencial(),
                    const SizedBox(height: 16),
                    _buildCardDreFechado(
                        drePeriodo, fluxoProjetado, perdasPeriodo, chave: 'dre'),
                    const SizedBox(height: 16),
                    _buildCardFluxoProjetado(fluxoProjetado),
                    const SizedBox(height: 16),
                    _buildCardFormasPagamento(dreFormas, chave: 'formas'),
                    const SizedBox(height: 16),
                    _buildCardPerdas(drePerdas, perdasPeriodo, chave: 'perdas'),
                    const SizedBox(height: 16),
                  ],

                  // Status do Caixa (saldo fica visível para operação)
                  _buildCardCaixa(statsCaixa),
                  const SizedBox(height: 16),

                  // Compras de hoje (notas de entrada processadas hoje)
                  if (podeVerTotais)
                    _buildCardComprasDia(statsComprasDia, chave: 'compras_dia'),
                  const SizedBox(height: 16),

                  if (lotesValidadeCritica.isNotEmpty) ...[
                    _buildCardProdutosValidade(dataService, lotesValidadeCritica),
                    const SizedBox(height: 16),
                  ],

                  // Vendas e Comissões dos Garçons
                  if (podeVerTotais)
                    _buildCardGarcons(rankingGarcons, chave: 'garcons'),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Grid de Métricas
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Pedidos Pendentes',
                          pedidosPendentes['quantidade'].toString(),
                          Colors.orange,
                          Icons.pending_actions,
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (podeVerTotais)
                        Expanded(
                          child: _buildMetricCard(
                            'Contas a Pagar',
                            NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$')
                                .format(contasPagar['total']),
                            Colors.red,
                            Icons.account_balance_wallet,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Top Produtos
                  if (podeVerTotais)
                    _buildCardTopProdutos(topProdutos, chave: 'top_produtos'),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Top Serviços
                  if (podeVerTotais)
                    _buildCardTopServicos(topServicos, chave: 'top_servicos'),
                  if (podeVerTotais) const SizedBox(height: 16),

                  // Backup
                  _buildCardBackup(dataService),
                  const SizedBox(height: 80),
                ],
              ),
            );
          },
        );

    if (widget.showAppBar) {
      return AppTheme.appBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: const Text('Dashboard'),
            centerTitle: MediaQuery.of(context).size.width >= 700,
            backgroundColor: Colors.transparent,
            elevation: 0,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.of(context).pop(),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.filter_alt),
                tooltip: 'Filtro de Data',
                onPressed: () => _mostrarDialogFiltroData(),
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Atualizar',
                onPressed: () => setState(() {}),
              ),
              const SyncStatusWidget(),
            ],
          ),
          body: body,
        ),
      );
    } else {
      return AppTheme.appBackground(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: body,
        ),
      );
    }
  }

  Map<String, dynamic> _calcularEstatisticasDia(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    // IMPORTANTE: Excluir vendas e pedidos cancelados
    final vendasDia = dataService.vendasBalcao.where((v) {
      if (v.isCancelada) return false; // Não incluir vendas canceladas
      return v.dataVenda.isAfter(inicio) &&
          v.dataVenda.isBefore(fim);
    }).toList();

    final pedidosDia = dataService.pedidos.where((p) {
      if (p.status.toLowerCase() == 'cancelado') return false; // Não incluir pedidos cancelados
      return p.dataPedido.isAfter(inicio) &&
          p.dataPedido.isBefore(fim);
    }).toList();

    double totalVendas = vendasDia.fold(0.0, (sum, v) => sum + v.valorTotal);
    double totalPedidos = pedidosDia.fold(0.0, (sum, p) => sum + p.totalRecebido);
    int quantidadeVendas = vendasDia.length;
    int quantidadePedidos = pedidosDia.length;

    return {
      'total': totalVendas + totalPedidos,
      'vendas': totalVendas,
      'pedidos': totalPedidos,
      'quantidadeVendas': quantidadeVendas,
      'quantidadePedidos': quantidadePedidos,
    };
  }

  Map<String, dynamic> _calcularEstatisticasMes(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    // IMPORTANTE: Excluir vendas e pedidos cancelados
    final vendasMes = dataService.vendasBalcao.where((v) {
      if (v.isCancelada) return false; // Não incluir vendas canceladas
      return v.dataVenda.isAfter(inicio) &&
          v.dataVenda.isBefore(fim);
    }).toList();

    final pedidosMes = dataService.pedidos.where((p) {
      if (p.status.toLowerCase() == 'cancelado') return false; // Não incluir pedidos cancelados
      return p.dataPedido.isAfter(inicio) &&
          p.dataPedido.isBefore(fim);
    }).toList();

    double totalVendas = vendasMes.fold(0.0, (sum, v) => sum + v.valorTotal);
    double totalPedidos = pedidosMes.fold(0.0, (sum, p) => sum + p.totalRecebido);
    int quantidadeVendas = vendasMes.length;
    int quantidadePedidos = pedidosMes.length;

    return {
      'total': totalVendas + totalPedidos,
      'vendas': totalVendas,
      'pedidos': totalPedidos,
      'quantidadeVendas': quantidadeVendas,
      'quantidadePedidos': quantidadePedidos,
    };
  }

  Map<String, dynamic> _calcularEstatisticasCaixa(DataService dataService) {
    final abertura = dataService.aberturaCaixaAtual;
    if (abertura == null) {
      return {
        'aberto': false,
        'saldo': 0.0,
        'sangrias': 0.0,
        'suprimentos': 0.0,
      };
    }

    final agora = DateTime.now();
    final inicioDia = DateTime(agora.year, agora.month, agora.day);
    final fimDia = inicioDia.add(const Duration(days: 1));

    // Vendas do caixa atual (somente do MESMO operador e dentro da janela do
    // caixa — getVendasDoCaixa já filtra por operador e pelo fechamento), ainda
    // restritas ao dia de hoje. ANTES isso somava TODAS as vendas do dia de
    // todos os operadores no saldo do caixa (valores se misturavam).
    final vendasDia = dataService.getVendasDoCaixa(abertura).where((v) {
      if (v.isCancelada) return false; // Não incluir vendas canceladas
      return v.dataVenda.isAfter(inicioDia) &&
          v.dataVenda.isBefore(fimDia);
    }).toList();

    double totalVendas = vendasDia.fold(0.0, (sum, v) => sum + v.valorTotal);

    // Sangrias e suprimentos do caixa atual
    final sangrias = dataService.getSangriasCaixaAtual();
    final suprimentos = dataService.getSuprimentosCaixaAtual();
    double totalSangrias = sangrias.fold(0.0, (sum, s) => sum + s.valor);
    double totalSuprimentos = suprimentos.fold(0.0, (sum, s) => sum + s.valor);

    // Saldo = valor inicial + vendas + suprimentos - sangrias
    double saldo = abertura.valorInicial + totalVendas + totalSuprimentos - totalSangrias;

    return {
      'aberto': true,
      'saldo': saldo,
      'valorInicial': abertura.valorInicial,
      'vendas': totalVendas,
      'sangrias': totalSangrias,
      'suprimentos': totalSuprimentos,
      'numero': abertura.numero,
    };
  }

  /// Formata quantidade para exibição (2 -> "2", 2.5 -> "2,5")
  String _fmtQuantidade(dynamic valor) {
    final num v = valor is num ? valor : 0;
    if (v == v.roundToDouble()) return v.toInt().toString();
    return v.toString().replaceAll('.', ',');
  }

  List<Map<String, dynamic>> _calcularTopProdutos(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    // IMPORTANTE: Excluir vendas canceladas
    final vendas = dataService.vendasBalcao.where((v) {
      if (v.isCancelada) return false; // Não incluir vendas canceladas
      return v.dataVenda.isAfter(inicio) &&
          v.dataVenda.isBefore(fim);
    }).toList();

    final produtosVendidos = <String, Map<String, dynamic>>{};

    for (final venda in vendas) {
      for (final item in venda.itens) {
        if (!item.isServico) {
          final nome = item.nome;
          if (!produtosVendidos.containsKey(nome)) {
            produtosVendidos[nome] = {
              'nome': nome,
              'quantidade': 0.0,
              'total': 0.0,
            };
          }
          produtosVendidos[nome]!['quantidade'] =
              (produtosVendidos[nome]!['quantidade'] as double) + item.quantidade;
          produtosVendidos[nome]!['total'] =
              (produtosVendidos[nome]!['total'] as double) +
                  (item.precoUnitario * item.quantidade);
        }
      }
    }

    final lista = produtosVendidos.values.toList();
    lista.sort((a, b) => (b['total'] as double).compareTo(a['total'] as double));

    return lista.take(20).toList();
  }

  List<Map<String, dynamic>> _calcularTopServicos(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    // IMPORTANTE: Excluir pedidos cancelados
    final pedidos = dataService.pedidos.where((p) {
      if (p.status.toLowerCase() == 'cancelado') return false; // Não incluir pedidos cancelados
      return p.dataPedido.isAfter(inicio) &&
          p.dataPedido.isBefore(fim);
    }).toList();

    final servicosVendidos = <String, Map<String, dynamic>>{};

    for (final pedido in pedidos) {
      for (final servico in pedido.servicos) {
        final nome = servico.descricao;
        if (!servicosVendidos.containsKey(nome)) {
          servicosVendidos[nome] = {
            'nome': nome,
            'quantidade': 0.0,
            'total': 0.0,
          };
        }
        servicosVendidos[nome]!['quantidade'] =
            (servicosVendidos[nome]!['quantidade'] as double) + 1;
        servicosVendidos[nome]!['total'] =
            (servicosVendidos[nome]!['total'] as double) +
                (servico.valor + servico.valorAdicional);
      }
    }

    final lista = servicosVendidos.values.toList();
    lista.sort((a, b) => (b['total'] as double).compareTo(a['total'] as double));

    return lista.take(20).toList();
  }

  Map<String, dynamic> _calcularPedidosPendentes(DataService dataService) {
    final pedidosPendentes = dataService.pedidos.where((p) {
      return p.status.toLowerCase() != 'cancelado' && !p.totalmenteRecebido;
    }).toList();

    double totalPendente = pedidosPendentes.fold(
      0.0,
      (sum, p) => sum + p.valorPendente,
    );

    return {
      'quantidade': pedidosPendentes.length,
      'total': totalPendente,
    };
  }

  /// Soma as taxas de maquininha cobradas no período selecionado.
  ///
  /// Vendas de balcão contam pela data da venda; pedidos contam pela data de
  /// recebimento do pagamento. Parcelas em aberto (fiado/crediário) não cobram
  /// taxa, porque a transação ainda não passou na maquininha.
  ResumoTaxas _calcularTaxasPagamento(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    final pagamentos = <PagamentoPedido>[];

    for (final v in dataService.vendasBalcao) {
      if (v.isCancelada) continue;
      if (!v.dataVenda.isAfter(inicio) || !v.dataVenda.isBefore(fim)) continue;
      if (v.pagamentos.isEmpty) {
        pagamentos.add(PagamentoPedido(
          id: v.id,
          tipo: v.tipoPagamento,
          valor: v.valorTotal,
          recebido: true,
        ));
      } else {
        for (final p in v.pagamentos) {
          if (p.recebido && p.valor > 0) pagamentos.add(p);
        }
      }
    }

    for (final pedido in dataService.pedidos) {
      if (pedido.status.toLowerCase() == 'cancelado') continue;
      for (final pag in pedido.pagamentos) {
        if (!pag.recebido || pag.valor <= 0) continue;
        final data = pag.dataRecebimento ?? pedido.dataPedido;
        if (data.isAfter(inicio) && data.isBefore(fim)) {
          pagamentos.add(pag);
        }
      }
    }

    return TaxaPagamentoService.resumir(dataService.empresaAtual, pagamentos);
  }

  Widget _buildCardTaxasPagamento(
    ResumoTaxas taxas,
    Map<String, dynamic> statsPeriodo, {
    required String chave,
  }) {
    final moeda = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final faturamento = (statsPeriodo['total'] as num?)?.toDouble() ?? 0.0;
    final percFaturamento =
        faturamento > 0 ? (taxas.totalTaxas / faturamento) * 100.0 : 0.0;

    final porForma = taxas.porForma.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.orange.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.orange.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.credit_card, color: Colors.orange),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Taxas de Maquininha',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _filtroCardAcao(chave),
              _acoesExportacao(() => DashRelatorio(
                titulo: 'Taxas de Maquininha',
                subtitulo: _tituloCard(chave),
                secoes: [
                  DashSecao('Indicador', ['Indicador', 'Valor'], [
                    ['Total em taxas', moeda.format(taxas.totalTaxas)],
                    ['Transações', taxas.quantidade.toString()],
                    [
                      '% do faturamento',
                      '${percFaturamento.toStringAsFixed(2)}%'
                    ],
                    ['Faturamento do período', moeda.format(faturamento)],
                  ]),
                  DashSecao('Por forma de pagamento', ['Forma', 'Taxa'], [
                    for (final e in porForma)
                      [e.key, moeda.format(e.value)],
                  ]),
                ],
              )),
            ],
          ),
          const SizedBox(height: 16),
          if (!taxas.temTaxas)
            const Text(
              'Nenhuma taxa registrada no período. Configure as taxas em Empresas → Formas de Pagamento (PDV).',
              style: TextStyle(color: Colors.white54, fontSize: 13),
            )
          else ...[
            Row(
              children: [
                Expanded(
                  child: _buildTaxaMetric(
                    'Total em taxas',
                    moeda.format(taxas.totalTaxas),
                    Colors.orange,
                  ),
                ),
                Expanded(
                  child: _buildTaxaMetric(
                    'Transações',
                    taxas.quantidade.toString(),
                    Colors.blue,
                  ),
                ),
                Expanded(
                  child: _buildTaxaMetric(
                    '% do faturamento',
                    '${percFaturamento.toStringAsFixed(2)}%',
                    Colors.purple,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Divider(color: Colors.white12),
            const SizedBox(height: 8),
            const Text(
              'Por forma de pagamento',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            ...porForma.map((e) {
              final pct = taxas.totalTaxas > 0
                  ? (e.value / taxas.totalTaxas) * 100.0
                  : 0.0;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      e.key,
                      style: const TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                    Text(
                      '${moeda.format(e.value)}  (${pct.toStringAsFixed(0)}%)',
                      style: const TextStyle(
                        color: Colors.orange,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildTaxaMetric(String label, String valor, Color cor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
        const SizedBox(height: 4),
        Text(
          valor,
          style: TextStyle(color: cor, fontSize: 16, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }

  Map<String, dynamic> _calcularContasPagar(DataService dataService) {
    final agora = DateTime.now();
    final contasPendentes = dataService.contasPagar.where((c) {
      return c.status != StatusContaPagar.pago && 
          c.status != StatusContaPagar.cancelado &&
          c.dataVencimento.isBefore(agora.add(const Duration(days: 30)));
    }).toList();

    double total = contasPendentes.fold(0.0, (sum, c) => sum + c.valor);

    return {
      'quantidade': contasPendentes.length,
      'total': total,
    };
  }

  Map<String, dynamic> _calcularReceitasDespesas(
    DataService dataService,
    DateTime inicioMes,
    DateTime fimMes,
  ) {
    double totalEntradas = 0;
    double totalSaidas = 0;

    // 1. Vendas Balcão (Entradas)
    final vendasMes = dataService.vendasBalcao.where((v) {
      if (v.isCancelada) return false;
      return v.dataVenda.isAfter(inicioMes) && v.dataVenda.isBefore(fimMes);
    }).toList();
    totalEntradas += vendasMes.fold(0.0, (sum, v) => sum + v.valorTotal);

    // 2. Pedidos - Recebimentos no período (Entradas)
    for (var p in dataService.pedidos.where((p) => p.status.toLowerCase() != 'cancelado')) {
      for (var pag in p.pagamentos.where((pag) => pag.recebido && pag.dataRecebimento != null)) {
        if (pag.dataRecebimento!.isAfter(inicioMes) && pag.dataRecebimento!.isBefore(fimMes)) {
          totalEntradas += pag.valor;
        }
      }
    }

    // 3. Suprimentos de Caixa (Entradas)
    final suprimentos = dataService.suprimentos.where((s) => s.data.isAfter(inicioMes) && s.data.isBefore(fimMes));
    totalEntradas += suprimentos.fold(0.0, (sum, s) => sum + s.valor);

    // 4. Sangrias de Caixa (Saídas)
    final sangrias = dataService.sangrias.where((s) => s.data.isAfter(inicioMes) && s.data.isBefore(fimMes));
    totalSaidas += sangrias.fold(0.0, (sum, s) => sum + s.valor);

    // 5. Contas Pagas (Saídas) - Apenas se não estiverem já na sangria
    final contasPagas = dataService.contasPagar.where((c) {
      if (c.status != StatusContaPagar.pago || c.dataPagamento == null) return false;
      return c.dataPagamento!.isAfter(inicioMes) && c.dataPagamento!.isBefore(fimMes);
    }).toList();

    for (var cp in contasPagas) {
      bool jaContabilizadoSgr = dataService.sangrias.any((s) => 
        s.data.day == cp.dataPagamento!.day && 
        s.valor == (cp.valorPago ?? cp.valor) && 
        s.motivo.contains(cp.descricao));
      
      if (!jaContabilizadoSgr) {
        totalSaidas += cp.valorPago ?? cp.valor;
      }
    }

    // 6. Consumo Interno da Loja (Saídas) - lançado no PDV/estoque
    final consumosInternosList = dataService.estoqueHistorico.where((h) => h.ehConsumoInterno).toList();
    for (var h in consumosInternosList) {
      totalSaidas += h.valorCusto ?? 0;
    }

    double lucroLiquido = totalEntradas - totalSaidas;

    return {
      'receitas': totalEntradas,
      'despesas': totalSaidas,
      'lucroLiquido': lucroLiquido,
      'vendas': totalEntradas, // Legado
      'pedidosRecebidos': 0.0, // Legado
    };
  }

  Map<String, dynamic> _calcularEstatisticasFiscal(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    final mapNfce = <String, NFCe>{};
    final mapNfe = <String, NFCe>{};

    // Coleção NFC-es do DataService. `ehNFe` (não `modelo == 55`) porque a
    // coluna `modelo` não existe no banco: nota carregada de lá vem com modelo
    // nulo e uma DANFE acabava contada como NFC-e.
    for (final n in dataService.nfces) {
      if (n.ehNFe) {
        mapNfe[n.id] = n;
      } else {
        mapNfce[n.id] = n;
      }
    }

    // Coleção NF-es do DataService
    for (final n in dataService.nfes) {
      if (n.ehNFCe) {
        mapNfce[n.id] = n;
      } else {
        mapNfe[n.id] = n;
      }
    }

    bool ehAutorizada(NFCe n) {
      final st = (n.status ?? '').toLowerCase();
      return st == 'autorizada' || st == 'sucesso' || st == 'aprovada';
    }

    bool estaNoPeriodo(DateTime data) {
      return (data.isAfter(inicio) || data.isAtSameMomentAs(inicio)) && data.isBefore(fim);
    }

    final nfcesPeriodo = mapNfce.values.where((n) => ehAutorizada(n) && estaNoPeriodo(n.dataEmissao)).toList();
    final nfesPeriodo = mapNfe.values.where((n) => ehAutorizada(n) && estaNoPeriodo(n.dataEmissao)).toList();

    final double totalNfce = nfcesPeriodo.fold(0.0, (sum, n) => sum + n.valorTotal);
    final double totalNfe = nfesPeriodo.fold(0.0, (sum, n) => sum + n.valorTotal);

    return {
      'totalNfce': totalNfce,
      'qtdNfce': nfcesPeriodo.length,
      'totalNfe': totalNfe,
      'qtdNfe': nfesPeriodo.length,
      'totalFiscal': totalNfce + totalNfe,
      'qtdTotal': nfcesPeriodo.length + nfesPeriodo.length,
    };
  }

  Widget _buildCardVendasFiscais(
    Map<String, dynamic> statsPeriodo,
    Map<String, dynamic> statsDia, {
    required String chave,
  }) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final totalNfce = statsPeriodo['totalNfce'] as double? ?? 0.0;
    final qtdNfce = statsPeriodo['qtdNfce'] as int? ?? 0;
    final totalNfe = statsPeriodo['totalNfe'] as double? ?? 0.0;
    final qtdNfe = statsPeriodo['qtdNfe'] as int? ?? 0;
    final totalFiscal = statsPeriodo['totalFiscal'] as double? ?? 0.0;

    final totalNfceDia = statsDia['totalNfce'] as double? ?? 0.0;
    final qtdNfceDia = statsDia['qtdNfce'] as int? ?? 0;
    final totalNfeDia = statsDia['totalNfe'] as double? ?? 0.0;
    final qtdNfeDia = statsDia['qtdNfe'] as int? ?? 0;            final tituloPeriodo = _periodosCards.containsKey(chave)
        ? _tituloCard(chave)
        : _periodoSelecionado == 'hoje'
            ? 'Hoje'
            : _periodoSelecionado == 'semana'
                ? 'Esta Semana'
                : _periodoSelecionado == 'mês'
                    ? 'Este Mês'
                    : 'Período Selecionado';

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Cabeçalho do Card
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.teal.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.receipt_long, color: Colors.tealAccent, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Vendas Fiscais (NFC-e & NF-e)',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Totais autorizados ($tituloPeriodo)',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Vendas Fiscais (NFC-e & NF-e)',
                  subtitulo: 'Totais autorizados ($tituloPeriodo)',
                  secoes: [
                    DashSecao(
                      'No período',
                      ['Documento', 'Quantidade', 'Valor'],
                      [
                        [
                          'NFC-e',
                          qtdNfce.toString(),
                          formato.format(totalNfce)
                        ],
                        [
                          'NF-e',
                          qtdNfe.toString(),
                          formato.format(totalNfe)
                        ],
                        [
                          'Total',
                          '${qtdNfce + qtdNfe}',
                          formato.format(totalFiscal)
                        ],
                      ],
                    ),
                    DashSecao('Hoje', ['Documento', 'Quantidade', 'Valor'], [
                      [
                        'NFC-e',
                        qtdNfceDia.toString(),
                        formato.format(totalNfceDia)
                      ],
                      [
                        'NF-e',
                        qtdNfeDia.toString(),
                        formato.format(totalNfeDia)
                      ],
                    ]),
                  ],
                )),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.teal.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.teal.withOpacity(0.4)),
                  ),
                  child: Text(
                    formato.format(totalFiscal),
                    style: const TextStyle(
                      color: Colors.tealAccent,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Colunas NFC-e e NF-e
            LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 550;

                final cardNfce = Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        const Color(0xFF0F3838).withOpacity(0.6),
                        const Color(0xFF164E4D).withOpacity(0.4),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.teal.withOpacity(0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.tealAccent.withOpacity(0.15),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.qr_code_2, color: Colors.tealAccent, size: 20),
                          ),
                          const SizedBox(width: 10),
                          const Text(
                            'NFC-e (Consumidor)',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        formato.format(totalNfce),
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$qtdNfce ${qtdNfce == 1 ? 'nota autorizada' : 'notas autorizadas'}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                      if (_periodoSelecionado != 'hoje') ...[
                        const SizedBox(height: 8),
                        Divider(color: Colors.white.withOpacity(0.1), height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Hoje:', style: TextStyle(color: Colors.white54, fontSize: 11)),
                            Text(
                              '${formato.format(totalNfceDia)} ($qtdNfceDia)',
                              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                );

                final cardNfe = Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        const Color(0xFF231F46).withOpacity(0.6),
                        const Color(0xFF2E295B).withOpacity(0.4),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.indigoAccent.withOpacity(0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.indigoAccent.withOpacity(0.15),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(Icons.description, color: Colors.indigoAccent, size: 20),
                          ),
                          const SizedBox(width: 10),
                          const Text(
                            'NF-e (Modelo 55)',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        formato.format(totalNfe),
                        style: const TextStyle(
                          color: Colors.indigoAccent,
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$qtdNfe ${qtdNfe == 1 ? 'nota autorizada' : 'notas autorizadas'}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                      if (_periodoSelecionado != 'hoje') ...[
                        const SizedBox(height: 8),
                        Divider(color: Colors.white.withOpacity(0.1), height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Hoje:', style: TextStyle(color: Colors.white54, fontSize: 11)),
                            Text(
                              '${formato.format(totalNfeDia)} ($qtdNfeDia)',
                              style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                );

                if (isWide) {
                  return Row(
                    children: [
                      Expanded(child: cardNfce),
                      const SizedBox(width: 12),
                      Expanded(child: cardNfe),
                    ],
                  );
                } else {
                  return Column(
                    children: [
                      cardNfce,
                      const SizedBox(height: 12),
                      cardNfe,
                    ],
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCardResumo(
    String titulo,
    Map<String, dynamic> stats,
    Color color,
    IconData icon, {
    required String chave,
  }) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: color, size: 28),
                ),
                const SizedBox(width: 16),
                Text(
                  titulo,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: titulo,
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao('Indicador', ['Indicador', 'Valor'], [
                      ['Total', formato.format(stats['total'])],
                      ['Vendas', formato.format(stats['vendas'])],
                      ['Pedidos', formato.format(stats['pedidos'])],
                      [
                        'Qtd. vendas',
                        stats['quantidadeVendas'].toString(),
                      ],
                      [
                        'Qtd. pedidos',
                        stats['quantidadePedidos'].toString(),
                      ],
                    ]),
                  ],
                )),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: _buildStatItem(
                    'Total',
                    formato.format(stats['total']),
                    Colors.green,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _buildStatItem(
                    'Vendas',
                    formato.format(stats['vendas']),
                    Colors.blue,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _buildStatItem(
                    'Pedidos',
                    formato.format(stats['pedidos']),
                    Colors.orange,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _buildStatItem(
                    'Qtd. Vendas',
                    stats['quantidadeVendas'].toString(),
                    Colors.purple,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatItem(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: Colors.white70,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 4),
          // FittedBox: valores grandes encolhem em vez de estourar a
          // coluna (no celular cada stat tem ~155px).
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                color: color,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCardCaixa(Map<String, dynamic> stats) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final estaAberto = stats['aberto'] as bool;

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: (estaAberto ? Colors.green : Colors.red).withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    estaAberto ? Icons.lock_open : Icons.lock,
                    color: estaAberto ? Colors.green : Colors.red,
                    size: 28,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        estaAberto ? 'Caixa Aberto' : 'Caixa Fechado',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (estaAberto && stats['numero'] != null)
                        Text(
                          stats['numero'],
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 14,
                          ),
                        ),
                    ],
                  ),
                ),
                _acoesExportacao(() => DashRelatorio(
                  titulo: estaAberto ? 'Caixa aberto' : 'Caixa fechado',
                  subtitulo: estaAberto && stats['numero'] != null
                      ? stats['numero'].toString()
                      : 'Hoje',
                  secoes: [
                    DashSecao('Resumo do caixa', ['Indicador', 'Valor'], [
                      [
                        'Saldo atual',
                        formato.format((stats['saldo'] as num?) ?? 0)
                      ],
                      [
                        'Valor inicial',
                        formato.format((stats['valorInicial'] as num?) ?? 0)
                      ],
                      [
                        'Vendas hoje',
                        formato.format((stats['vendas'] as num?) ?? 0)
                      ],
                      [
                        'Sangrias',
                        formato.format((stats['sangrias'] as num?) ?? 0)
                      ],
                      [
                        'Suprimentos',
                        formato.format((stats['suprimentos'] as num?) ?? 0)
                      ],
                    ]),
                  ],
                )),
              ],
            ),
            if (estaAberto) ...[
              const SizedBox(height: 20),
              _buildStatItem(
                'Saldo Atual',
                formato.format(stats['saldo']),
                Colors.green,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _buildStatItem(
                      'Valor Inicial',
                      formato.format(stats['valorInicial']),
                      Colors.blue,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildStatItem(
                      'Vendas Hoje',
                      formato.format(stats['vendas']),
                      Colors.purple,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Card com o total vendido pelos GARÇONS e suas comissões no período.
  Widget _buildCardGarcons(List<GarcomResumo> ranking, {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final totalVendido = ranking.fold<double>(0, (s, r) => s + r.totalVendido);
    final totalComissao = ranking.fold<double>(0, (s, r) => s + r.totalComissao);
    final top3 = ranking.take(3).toList();
    final medalhas = ['🥇', '🥈', '🥉'];

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.deepOrangeAccent.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.emoji_events_outlined, color: Colors.amberAccent, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Garçons',
                        style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        'Vendas e comissões do período',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Garçons',
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao('Resumo', ['Indicador', 'Valor'], [
                      ['Total vendido', formato.format(totalVendido)],
                      ['Comissões', formato.format(totalComissao)],
                    ]),
                    DashSecao(
                      'Ranking',
                      ['Funcionário', 'Vendido', '%', 'Comissão'],
                      [
                        for (final r in ranking)
                          [
                            r.funcionario.nome,
                            formato.format(r.totalVendido),
                            '${r.percentual.toStringAsFixed(1)}%',
                            formato.format(r.totalComissao),
                          ],
                      ],
                    ),
                  ],
                )),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: _buildStatItem('Total Vendido', formato.format(totalVendido), Colors.greenAccent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _buildStatItem('Comissões', formato.format(totalComissao), Colors.orangeAccent),
                ),
              ],
            ),
            if (top3.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Divider(color: Colors.white12, height: 1),
              const SizedBox(height: 12),
              ...top3.asMap().entries.map((e) {
                final item = e.value;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Text(medalhas[e.key], style: const TextStyle(fontSize: 18)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          item.funcionario.nome,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                      ),
                      Text(
                        '${formato.format(item.totalVendido)}  •  ${item.percentual.toStringAsFixed(1)}%',
                        style: TextStyle(
                          color: e.key == 0 ? Colors.amberAccent : Colors.white70,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }

  Map<String, dynamic> _calcularEstatisticasCompras(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    // Notas de entrada processadas no período: só conta as nota processadas
    // (não rascunhos nem canceladas), pois só nessas há valor real registrado.
    final notas = dataService.notasEntrada.where((n) {
      if (n.isRascunho || n.isCancelada) return false;
      if (n.valorTotal == null) return false;
      return n.dataProcessamento != null &&
          n.dataProcessamento!.isAfter(inicio) &&
          n.dataProcessamento!.isBefore(fim);
    }).toList();

    final total = notas.fold(0.0, (s, n) => s + (n.valorTotal ?? 0.0));

    return {
      'total': total,
      'quantidade': notas.length,
    };
  }

  Widget _buildMetricCard(
    String title,
    String value,
    Color color,
    IconData icon,
  ) {
    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Icon(icon, color: color, size: 32),
            const SizedBox(height: 8),
            Text(
              title,
              style: TextStyle(
                color: Colors.white70,
                fontSize: 12,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                color: color,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCardProdutosValidade(
    DataService dataService,
    List<LoteProduto> lotes,
  ) {
    final hoje = DateTime.now();
    final hojeDia = DateTime(hoje.year, hoje.month, hoje.day);
    final exibidos = lotes.take(8).toList();

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.9),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  color: Colors.orangeAccent,
                  size: 24,
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Produtos próximos do vencimento',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Produtos próximos do vencimento',
                  subtitulo: 'Vencidos ou com validade nos próximos 30 dias',
                  secoes: [
                    DashSecao(
                      'Lotes em atenção',
                      ['Produto', 'Lote', 'Quantidade', 'Validade'],
                      [
                        for (final lote in lotes)
                          [
                            dataService.getProdutoById(lote.produtoId)?.nome ??
                                'Produto ${lote.produtoId}',
                            lote.numeroLote.isEmpty ? '(sem nº)' : lote.numeroLote,
                            lote.quantidade.toString(),
                            lote.dataValidade == null
                                ? '—'
                                : DateFormat('dd/MM/yyyy')
                                    .format(lote.dataValidade!),
                          ],
                      ],
                    ),
                  ],
                )),
                Text(
                  '${lotes.length} lote(s)',
                  style: const TextStyle(
                    color: Colors.orangeAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Vencidos ou com validade nos próximos 30 dias',
              style: TextStyle(color: Colors.white54, fontSize: 11),
            ),
            const SizedBox(height: 10),
            ...exibidos.map((lote) {
              final validade = lote.dataValidade!;
              final diaValidade =
                  DateTime(validade.year, validade.month, validade.day);
              final diasRestantes = diaValidade.difference(hojeDia).inDays;
              final vencido = diasRestantes < 0;
              final corStatus = vencido ? Colors.redAccent : Colors.orangeAccent;
              final produtoNome =
                  dataService.getProdutoById(lote.produtoId)?.nome ??
                  'Produto ${lote.produtoId}';
              final status = vencido
                  ? 'Vencido há ${diasRestantes.abs()} dia(s)'
                  : (diasRestantes == 0
                      ? 'Vence hoje'
                      : 'Vence em $diasRestantes dia(s)');

              return Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(
                  color: corStatus.withOpacity(0.07),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: corStatus.withOpacity(0.25)),
                ),
                child: Row(
                  children: [
                    Icon(
                      vencido ? Icons.error_outline : Icons.schedule,
                      color: corStatus,
                      size: 18,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            produtoNome,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            'Lote ${lote.numeroLote.isEmpty ? '(sem nº)' : lote.numeroLote} · Qtd ${lote.quantidade}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          DateFormat('dd/MM/yyyy').format(validade),
                          style: TextStyle(
                            color: corStatus,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          status,
                          style: TextStyle(color: corStatus, fontSize: 10),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
            if (lotes.length > exibidos.length)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'E mais ${lotes.length - exibidos.length} lote(s) em atenção',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFiltroData() {
    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.blue.withOpacity(0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.date_range, color: Colors.blue, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _getTituloPeriodo(),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    'Período selecionado',
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.6),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.edit, color: Colors.blue),
              tooltip: 'Alterar período',
              onPressed: () => _mostrarDialogFiltroData(),
            ),
          ],
        ),
      ),
    );
  }

  void _mostrarDialogFiltroData() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Filtro de Data',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Opções rápidas
            _buildOpcaoPeriodo('hoje', 'Hoje', Icons.today),
            const SizedBox(height: 8),
            _buildOpcaoPeriodo('semana', 'Esta Semana', Icons.calendar_view_week),
            const SizedBox(height: 8),
            _buildOpcaoPeriodo('mês', 'Este Mês', Icons.calendar_month),
            const SizedBox(height: 8),
            _buildOpcaoPeriodo('personalizado', 'Período Personalizado', Icons.date_range),
            
            // Seletores de data personalizada
            if (_periodoSelecionado == 'personalizado') ...[
              const SizedBox(height: 16),
              const Divider(color: Colors.white24),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Data Início',
                          style: TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                        const SizedBox(height: 8),
                        InkWell(
                          onTap: () async {
                            final data = await showDatePicker(
                              context: context,
                              initialDate: _dataInicioCustomizada ?? DateTime.now(),
                              firstDate: DateTime(2020),
                              lastDate: DateTime.now(),
                              builder: (context, child) {
                                return Theme(
                                  data: Theme.of(context).copyWith(
                                    colorScheme: const ColorScheme.dark(
                                      primary: Colors.blue,
                                      onPrimary: Colors.white,
                                      surface: Color(0xFF1E1E2E),
                                      onSurface: Colors.white,
                                    ),
                                  ),
                                  child: child!,
                                );
                              },
                            );
                            if (data != null) {
                              setState(() {
                                _dataInicioCustomizada = DateTime(data.year, data.month, data.day);
                              });
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.05),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white.withOpacity(0.2)),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.calendar_today, size: 18, color: Colors.blue),
                                const SizedBox(width: 8),
                                Text(
                                  _dataInicioCustomizada != null
                                      ? DateFormat('dd/MM/yyyy').format(_dataInicioCustomizada!)
                                      : 'Selecionar',
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Data Fim',
                          style: TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                        const SizedBox(height: 8),
                        InkWell(
                          onTap: () async {
                            final data = await showDatePicker(
                              context: context,
                              initialDate: _dataFimCustomizada ?? DateTime.now(),
                              firstDate: _dataInicioCustomizada ?? DateTime(2020),
                              lastDate: DateTime.now(),
                              builder: (context, child) {
                                return Theme(
                                  data: Theme.of(context).copyWith(
                                    colorScheme: const ColorScheme.dark(
                                      primary: Colors.blue,
                                      onPrimary: Colors.white,
                                      surface: Color(0xFF1E1E2E),
                                      onSurface: Colors.white,
                                    ),
                                  ),
                                  child: child!,
                                );
                              },
                            );
                            if (data != null) {
                              setState(() {
                                _dataFimCustomizada = DateTime(data.year, data.month, data.day).add(const Duration(days: 1));
                              });
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.05),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white.withOpacity(0.2)),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.calendar_today, size: 18, color: Colors.blue),
                                const SizedBox(width: 8),
                                Text(
                                  _dataFimCustomizada != null
                                      ? DateFormat('dd/MM/yyyy').format(_dataFimCustomizada!.subtract(const Duration(days: 1)))
                                      : 'Selecionar',
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            onPressed: () {
              if (_periodoSelecionado == 'personalizado' && 
                  (_dataInicioCustomizada == null || _dataFimCustomizada == null)) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Selecione as datas de início e fim'),
                    backgroundColor: Colors.red,
                  ),
                );
                return;
              }
              Navigator.pop(context);
              setState(() {});
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
            ),
            child: const Text('Aplicar'),
          ),
        ],
      ),
    );
  }

  Widget _buildOpcaoPeriodo(String periodo, String label, IconData icon) {
    final isSelected = _periodoSelecionado == periodo;
    return InkWell(
      onTap: () {
        setState(() {
          _periodoSelecionado = periodo;
        });
      },
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected
              ? Colors.blue.withOpacity(0.3)
              : Colors.white.withOpacity(0.05),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? Colors.blue : Colors.white.withOpacity(0.1),
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, color: isSelected ? Colors.blue : Colors.white70, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.white70,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
            if (isSelected)
              const Icon(Icons.check, color: Colors.blue, size: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildCardTopProdutos(List<Map<String, dynamic>> topProdutos,
      {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.green.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.trending_up, color: Colors.green, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    'Top 5 Produtos ${_labelCard(chave)}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Top produtos ${_labelCard(chave)}',
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao(
                      'Produtos mais vendidos',
                      ['#', 'Produto', 'Quantidade', 'Total'],
                      [
                        for (var i = 0; i < topProdutos.length; i++)
                          [
                            '${i + 1}',
                            topProdutos[i]['nome'].toString(),
                            _fmtQuantidade(topProdutos[i]['quantidade']),
                            formato.format(topProdutos[i]['total']),
                          ],
                      ],
                    ),
                  ],
                )),
              ],
            ),
            const SizedBox(height: 16),
            if (topProdutos.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16.0),
                child: Center(
                  child: Text(
                    'Nenhum produto vendido este mês',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              )
            else
              ...topProdutos.asMap().entries.map((entry) {
                final index = entry.key;
                final produto = entry.value;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: Colors.green.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Center(
                          child: Text(
                            '${index + 1}',
                            style: const TextStyle(
                              color: Colors.green,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              produto['nome'],
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              '${_fmtQuantidade(produto['quantidade'])} unidades',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        formato.format(produto['total']),
                        style: const TextStyle(
                          color: Colors.green,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
          ],
        ),
      ),
    );
  }

  String _getLabelPeriodo(String periodo) {
    switch (periodo) {
      case 'hoje':
        return 'do Dia';
      case 'semana':
        return 'da Semana';
      case 'mês':
        return 'do Mês';
      case 'personalizado':
        return 'do Período';
      default:
        return 'do Mês';
    }
  }

  Widget _buildCardTopServicos(List<Map<String, dynamic>> topServicos,
      {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.star, color: Colors.orange, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    'Top 5 Serviços ${_labelCard(chave)}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Top serviços ${_labelCard(chave)}',
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao(
                      'Serviços mais vendidos',
                      ['#', 'Serviço', 'Quantidade', 'Total'],
                      [
                        for (var i = 0; i < topServicos.length; i++)
                          [
                            '${i + 1}',
                            topServicos[i]['nome'].toString(),
                            _fmtQuantidade(topServicos[i]['quantidade']),
                            formato.format(topServicos[i]['total']),
                          ],
                      ],
                    ),
                  ],
                )),
              ],
            ),
            const SizedBox(height: 16),
            if (topServicos.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16.0),
                child: Center(
                  child: Text(
                    'Nenhum serviço realizado este mês',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              )
            else
              ...topServicos.asMap().entries.map((entry) {
                final index = entry.key;
                final servico = entry.value;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: Colors.orange.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Center(
                          child: Text(
                            '${index + 1}',
                            style: const TextStyle(
                              color: Colors.orange,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              servico['nome'],
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              '${_fmtQuantidade(servico['quantidade'])} realizados',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        formato.format(servico['total']),
                        style: const TextStyle(
                          color: Colors.orange,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
          ],
        ),
      ),
    );
  }

  /// Vendas de balcão + pedidos do período em movimentos (data/hora + valor),
  /// já sem os cancelados — mesma regra dos outros cálculos do dashboard.
  List<MovimentoHora> _movimentosDoPeriodo(
    DataService dataService,
    DateTime inicio,
    DateTime fim,
  ) {
    return <MovimentoHora>[
      for (final venda in dataService.vendasBalcao)
        if (!venda.isCancelada &&
            venda.dataVenda.isAfter(inicio) &&
            venda.dataVenda.isBefore(fim))
          MovimentoHora(venda.dataVenda, venda.valorTotal),
      for (final pedido in dataService.pedidos)
        if (pedido.status.toLowerCase() != 'cancelado' &&
            pedido.dataPedido.isAfter(inicio) &&
            pedido.dataPedido.isBefore(fim))
          MovimentoHora(pedido.dataPedido, pedido.totalRecebido),
    ];
  }

  Widget _buildCardGraficoReceitas(Map<String, dynamic> dados,
      {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final receitas = dados['receitas'] as double;
    final despesas = dados['despesas'] as double;
    final lucroLiquido = dados['lucroLiquido'] as double;
    
    final maxValor = [receitas, despesas, lucroLiquido.abs()].reduce((a, b) => a > b ? a : b);
    final alturaGrafico = 200.0;

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.green.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.trending_up, color: Colors.green, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    'Receitas vs Despesas ${_labelCard(chave)}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Receitas vs Despesas ${_labelCard(chave)}',
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao('Resumo financeiro', ['Indicador', 'Valor'], [
                      ['Receitas', formato.format(receitas)],
                      ['Despesas', formato.format(despesas)],
                      ['Lucro líquido', formato.format(lucroLiquido)],
                    ]),
                  ],
                )),
              ],
            ),
            const SizedBox(height: 24),
            
            // Gráfico de barras
            if (maxValor > 0) ...[
              SizedBox(
                height: alturaGrafico + 60, // Aumentado para evitar overflow dos textos abaixo das barras
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // Barra de Receitas
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Container(
                            width: double.infinity,
                            height: (receitas / maxValor) * alturaGrafico,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: [
                                  Colors.green.shade600,
                                  Colors.green.shade400,
                                ],
                              ),
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(8),
                                topRight: Radius.circular(8),
                              ),
                            ),
                            child: Center(
                              child: Text(
                                formato.format(receitas),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Receitas',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    
                    // Barra de Despesas
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Container(
                            width: double.infinity,
                            height: (despesas / maxValor) * alturaGrafico,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: [
                                  Colors.red.shade600,
                                  Colors.red.shade400,
                                ],
                              ),
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(8),
                                topRight: Radius.circular(8),
                              ),
                            ),
                            child: Center(
                              child: Text(
                                formato.format(despesas),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Despesas',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    
                    // Barra de Lucro Líquido
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Container(
                            width: double.infinity,
                            height: (lucroLiquido.abs() / maxValor) * alturaGrafico,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: lucroLiquido >= 0
                                    ? [
                                        Colors.blue.shade600,
                                        Colors.blue.shade400,
                                      ]
                                    : [
                                        Colors.red.shade800,
                                        Colors.red.shade600,
                                      ],
                              ),
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(8),
                                topRight: Radius.circular(8),
                              ),
                            ),
                            child: Center(
                              child: Text(
                                formato.format(lucroLiquido),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Lucro Líquido',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ] else ...[
              const Padding(
                padding: EdgeInsets.all(32.0),
                child: Center(
                  child: Text(
                    'Nenhum dado financeiro este mês',
                    style: TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            ],
            
            const SizedBox(height: 20),
            
            // Resumo em números
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: lucroLiquido >= 0
                    ? Colors.green.withOpacity(0.1)
                    : Colors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: lucroLiquido >= 0
                      ? Colors.green.withOpacity(0.3)
                      : Colors.red.withOpacity(0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    lucroLiquido >= 0 ? Icons.arrow_upward : Icons.arrow_downward,
                    color: lucroLiquido >= 0 ? Colors.green : Colors.red,
                    size: 32,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Lucro Líquido',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          formato.format(lucroLiquido),
                          style: TextStyle(
                            color: lucroLiquido >= 0 ? Colors.green : Colors.red,
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Text(
                        'Receitas',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        formato.format(receitas),
                        style: const TextStyle(
                          color: Colors.green,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Despesas',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        formato.format(despesas),
                        style: const TextStyle(
                          color: Colors.red,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _gerarBackupTotal(DataService dataService) {
    try {
      final now = DateTime.now();
      final timestamp = DateFormat('yyyyMMdd_HHmm').format(now);
      
      final Map<String, dynamic> backup = dataService.exportarBackupCompleto();
      final jsonContent = jsonEncode(backup);
      final fileName = 'backup_exodo_${timestamp}.json';
      
      html_helper.downloadFile(jsonContent, fileName, 'application/json');
      
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✅ Backup gerado com sucesso! Download iniciado.'),
          backgroundColor: Colors.green,
          duration: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      debugPrint('Erro ao gerar backup: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('❌ Erro ao gerar backup: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Widget _buildCardCompras(Map<String, dynamic> statsCompras,
      {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final total = (statsCompras['total'] as num?)?.toDouble() ?? 0.0;
    final qtd = (statsCompras['quantidade'] as num?)?.toInt() ?? 0;

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.indigo.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.shopping_cart, color: Colors.indigoAccent, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Compras / Notas de Entrada',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Compras / Notas de Entrada',
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao('Resumo', ['Indicador', 'Valor'], [
                      ['Valor total', formato.format(total)],
                      ['Notas processadas', qtd.toString()],
                    ]),
                  ],
                )),
                if (total > 0)
                  Text(
                    formato.format(total),
                    style: const TextStyle(
                      color: Colors.indigoAccent,
                      fontWeight: FontWeight.bold,
                      fontSize: 20,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (total > 0) ...[
              _buildStatItem(
                'Valor',
                formato.format(total),
                Colors.indigo,
              ),
              const SizedBox(width: 12),
              _buildStatItem(
                'Notas',
                qtd.toInt().toString(),
                Colors.purple,
              ),
            ],
            if (total <= 0)
              const Text(
                'Nenhuma compra encontrada no período.',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCardComprasDia(
    Map<String, dynamic> statsDia, {
    required String chave,
  }) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final total = (statsDia['total'] as num?)?.toDouble() ?? 0.0;
    final qtd = (statsDia['quantidade'] as num?)?.toInt() ?? 0;

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.indigo.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.shopping_cart, color: Colors.indigoAccent, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Compras Hoje',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Compras Hoje',
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao('Resumo', ['Indicador', 'Valor'], [
                      ['Valor total', formato.format(total)],
                      ['Notas processadas', qtd.toString()],
                    ]),
                  ],
                )),
                if (total > 0)
                  Text(
                    formato.format(total),
                    style: const TextStyle(
                      color: Colors.indigoAccent,
                      fontWeight: FontWeight.bold,
                      fontSize: 20,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (total > 0) ...[
              _buildStatItem(
                'Valor',
                formato.format(total),
                Colors.indigo,
              ),
              const SizedBox(width: 12),
              _buildStatItem(
                'Notas',
                qtd.toInt().toString(),
                Colors.purple,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCardBackup(DataService dataService) {
    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.security, color: Colors.orange, size: 28),
                ),
                const SizedBox(width: 16),
                const Expanded(
                  child: Text(
                    'Segurança e Backup',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text(
              'O sistema já realiza cópias automáticas em tempo real na nuvem. Use esta função para baixar uma cópia de segurança manual de todos os seus dados para conferência ou migração.',
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () => _gerarBackupTotal(dataService),
                icon: const Icon(Icons.download),
                label: const Text('GERAR BACKUP TOTAL (JSON)'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange.shade800,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  elevation: 4,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ===================================================================
  // DRE FECHADO • FLUXO PROJETADO • FORMAS DE PAGAMENTO • PERDAS
  // ===================================================================

  /// Ações CSV/PDF comuns a todos os cards do Dashboard.
  Widget _acoesExportacao(DashRelatorio Function() relatorio) {
    Widget botao(IconData icone, String tooltip, Color cor, bool pdf) {
      return IconButton(
        tooltip: tooltip,
        iconSize: 18,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        color: cor,
        icon: Icon(icone),
        onPressed: () => _exportarRelatorio(relatorio, pdf: pdf),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        botao(Icons.grid_on, 'Exportar CSV', Colors.white70, false),
        botao(Icons.picture_as_pdf, 'Gerar PDF', Colors.greenAccent, true),
      ],
    );
  }

  Future<void> _exportarRelatorio(
    DashRelatorio Function() montar, {
    required bool pdf,
  }) async {
    try {
      final relatorio = montar();
      if (pdf) {
        await DashboardExportService.exportarPdf(relatorio);
      } else {
        final salvo = await DashboardExportService.exportarCsv(relatorio);
        if (!salvo) return; // usuário cancelou o diálogo
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(pdf
              ? 'PDF de "${relatorio.titulo}" gerado.'
              : 'CSV de "${relatorio.titulo}" exportado.'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Erro ao exportar: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Widget _cardGerencial({
    required String titulo,
    required String subtitulo,
    required IconData icone,
    required Color cor,
    required List<Widget> children,
    Widget? acao,
    String? filtroChave,
  }) {
    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cor.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icone, color: cor, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        titulo,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        subtitulo,
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.6),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (filtroChave != null) _filtroCardAcao(filtroChave),
                if (acao != null) acao,
              ],
            ),
            const SizedBox(height: 16),
            ...children,
          ],
        ),
      ),
    );
  }

  /// DRE fechado: receita − CMV − taxas − comissões − perdas − despesas.
  Widget _buildCardDreFechado(
    DreResultado dre,
    FluxoProjetado fluxo,
    List<PerdaItem> perdas, {
    required String chave,
  }) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final corLucro = dre.lucroLiquido >= 0 ? Colors.green : Colors.red;
    final despesas = dre.despesasPorCategoria.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return _cardGerencial(
      titulo: 'DRE fechado (lucro líquido)',
      subtitulo:
          'Receita − custos − taxas − comissões − perdas − despesas • $_tituloCard(chave)',
      icone: Icons.insights,
      cor: Colors.teal,
      filtroChave: chave,
      acao: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton.icon(
            onPressed: () => _exportarCsvDre(dre, fluxo, perdas),
            icon: const Icon(Icons.grid_on, size: 16),
            label: const Text('CSV'),
            style: TextButton.styleFrom(foregroundColor: Colors.white70),
          ),
          TextButton.icon(
            onPressed: _gerandoPdfDre
                ? null
                : () => _exportarPdfDre(dre, fluxo, perdas),
            icon: _gerandoPdfDre
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.picture_as_pdf, size: 18),
            label: const Text('PDF'),
            style: TextButton.styleFrom(foregroundColor: Colors.greenAccent),
          ),
        ],
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: _buildStatItem(
                  'Receita bruta', formato.format(dre.receitaBruta), Colors.blue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildStatItem(
                  'Lucro líquido', formato.format(dre.lucroLiquido), corLucro),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildStatItem('Margem líquida',
                  '${dre.margemLiquida.toStringAsFixed(1)}%', Colors.purple),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildStatItem('Ponto de equilíbrio',
                  formato.format(dre.pontoEquilibrio), Colors.amber),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.05),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white.withOpacity(0.1)),
          ),
          child: Column(
            children: [
              _linhaDre('(-) Custo das mercadorias (CMV)',
                  formato.format(dre.cmv), Colors.orange),
              _linhaDre('(-) Taxas de cartão/maquininha',
                  formato.format(dre.taxas), Colors.orange),
              _linhaDre('(-) Comissões de vendedores',
                  formato.format(dre.comissoes), Colors.orange),
              _linhaDre('(-) Perdas, quebras e consumo',
                  formato.format(dre.perdas), Colors.orange),
              _linhaDre('(-) Despesas pagas (${despesas.length} categorias)',
                  formato.format(dre.despesas), Colors.orange),
              const Divider(color: Colors.white24, height: 16),
              _linhaDre('= LUCRO LÍQUIDO',
                  formato.format(dre.lucroLiquido), corLucro,
                  bold: true),
            ],
          ),
        ),
        if (despesas.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'DESPESAS POR CATEGORIA',
            style: TextStyle(
              color: Colors.white.withOpacity(0.5),
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          for (final e in despesas.take(10))
            _linhaDre(e.key, formato.format(e.value), Colors.white70),
        ] else ...[
          const SizedBox(height: 12),
          Text(
            'Nenhuma despesa paga no período. Lance em Contas a Pagar para o lucro líquido ficar completo.',
            style: TextStyle(
              color: Colors.white.withOpacity(0.5),
              fontSize: 11,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCardFluxoProjetado(FluxoProjetado fluxo) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final df = DateFormat('dd/MM');

    Widget linhaSemana(SemanaFluxo s) {
      final cor = s.saldoAcumulado < 0 ? Colors.redAccent : Colors.white;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            SizedBox(
              width: 88,
              child: Text(
                '${df.format(s.inicio)}-${df.format(s.fim)}',
                style: const TextStyle(fontSize: 10, color: Colors.white54),
              ),
            ),
            Expanded(
              child: Text(
                formato.format(s.entradas),
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 10, color: Colors.greenAccent),
              ),
            ),
            Expanded(
              child: Text(
                formato.format(s.saidas),
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 10, color: Colors.redAccent),
              ),
            ),
            Expanded(
              child: Text(
                s.saldoAcumulado < 0
                    ? '⚠ ${formato.format(s.saldoAcumulado)}'
                    : formato.format(s.saldoAcumulado),
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: cor,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return _cardGerencial(
      titulo: 'Fluxo de caixa projetado',
      subtitulo: 'Saldo de hoje + 30 / 60 / 90 dias',
      icone: Icons.trending_up,
      cor: Colors.lightBlueAccent,
      acao: _acoesExportacao(() => DashRelatorio(
        titulo: 'Fluxo de caixa projetado',
        subtitulo: 'Saldo de hoje + 30 / 60 / 90 dias',
        secoes: [
          DashSecao('Indicador', ['Indicador', 'Valor'], [
            ['Saldo hoje', formato.format(fluxo.saldoHoje)],
            ['Saldo em 30 dias', formato.format(fluxo.saldoProjetado(30))],
            ['Saldo em 60 dias', formato.format(fluxo.saldoProjetado(60))],
            ['Saldo em 90 dias', formato.format(fluxo.saldoProjetado(90))],
            ['A receber em atraso',
                formato.format(fluxo.recebimentosAtrasados)],
            ['A pagar em atraso', formato.format(fluxo.pagamentosAtrasados)],
          ]),
          DashSecao(
            'Semana a semana',
            ['Semana', 'Entradas', 'Saídas', 'Saldo acumulado'],
            [
              for (final s in fluxo.semanas)
                [
                  '${df.format(s.inicio)} a ${df.format(s.fim)}',
                  formato.format(s.entradas),
                  formato.format(s.saidas),
                  formato.format(s.saldoAcumulado),
                ],
            ],
          ),
        ],
      )),
      children: [
        Row(
          children: [
            Expanded(
              child: _buildStatItem(
                  'Saldo hoje', formato.format(fluxo.saldoHoje), Colors.blue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildStatItem(
                'Em 30 dias',
                formato.format(fluxo.saldoProjetado(30)),
                fluxo.saldoProjetado(30) < 0 ? Colors.red : Colors.green,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildStatItem(
                'Em 60 dias',
                formato.format(fluxo.saldoProjetado(60)),
                fluxo.saldoProjetado(60) < 0 ? Colors.red : Colors.green,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildStatItem(
                'Em 90 dias',
                formato.format(fluxo.saldoProjetado(90)),
                fluxo.saldoProjetado(90) < 0 ? Colors.red : Colors.green,
              ),
            ),
          ],
        ),
        if (fluxo.recebimentosAtrasados > 0 ||
            fluxo.pagamentosAtrasados > 0) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.red.withOpacity(0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.redAccent.withOpacity(0.35)),
            ),
            child: Column(
              children: [
                _linhaDre('A receber em atraso',
                    formato.format(fluxo.recebimentosAtrasados), Colors.orange),
                _linhaDre('A pagar em atraso',
                    formato.format(fluxo.pagamentosAtrasados), Colors.redAccent),
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        Row(
          children: [
            const SizedBox(width: 88, child: Text('SEMANA', style: _estiloCabecalhoTabela)),
            Expanded(
                child: Text('ENTRADAS',
                    textAlign: TextAlign.right, style: _estiloCabecalhoTabela)),
            Expanded(
                child: Text('SAÍDAS',
                    textAlign: TextAlign.right, style: _estiloCabecalhoTabela)),
            Expanded(
                child: Text('ACUMULADO',
                    textAlign: TextAlign.right, style: _estiloCabecalhoTabela)),
          ],
        ),
        const Divider(color: Colors.white12, height: 12),
        for (final s in fluxo.semanas) linhaSemana(s),
      ],
    );
  }

  Widget _buildCardFormasPagamento(DreResultado dre, {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    double bruto = 0, taxas = 0, aReceber = 0;
    int qtd = 0;
    for (final f in dre.formas) {
      bruto += f.bruto;
      taxas += f.taxa;
      aReceber += f.aReceber;
      qtd += f.quantidade;
    }

    return _cardGerencial(
      titulo: 'Conciliação por forma de pagamento',
      subtitulo: 'Bruto, taxa e líquido • $_tituloCard(chave)',
      icone: Icons.credit_card,
      cor: Colors.deepPurpleAccent,
      filtroChave: chave,
      acao: _acoesExportacao(() => DashRelatorio(
        titulo: 'Conciliação por forma de pagamento',
        subtitulo: _tituloCard(chave),
        secoes: [
          DashSecao('Totais', ['Indicador', 'Valor'], [
            ['Total conciliado', formato.format(bruto)],
            ['Taxas pagas', formato.format(taxas)],
            ['Líquido', formato.format(bruto - taxas)],
            ['A receber', formato.format(aReceber)],
            ['Pagamentos', qtd.toString()],
          ]),
          DashSecao(
            'Detalhe por forma',
            ['Forma', 'Qtde', 'Bruto', 'Taxa', 'Líquido', 'A receber', 'Crédito'],
            [
              for (final f in dre.formas)
                [
                  f.rotulo,
                  f.quantidade.toString(),
                  formato.format(f.bruto),
                  formato.format(f.taxa),
                  formato.format(f.liquido),
                  formato.format(f.aReceber),
                  f.prazo,
                ],
            ],
          ),
        ],
      )),
      children: [
        Row(
          children: [
            Expanded(
              child: _buildStatItem(
                  'Total conciliado', formato.format(bruto), Colors.blue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildStatItem(
                  'Taxas pagas', formato.format(taxas), Colors.orange),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildStatItem('Líquido', formato.format(bruto - taxas),
                  Colors.green),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildStatItem('A receber', formato.format(aReceber),
                  Colors.amber),
            ),
          ],
        ),
        if (dre.formas.isEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Nenhum pagamento no período.',
            style: TextStyle(color: Colors.white.withOpacity(0.5), fontSize: 11),
          ),
        ] else ...[
          const SizedBox(height: 14),
          Text(
            '$qtd pagamentos no período',
            style: TextStyle(color: Colors.white.withOpacity(0.5), fontSize: 11),
          ),
          const SizedBox(height: 6),
          for (final f in dre.formas)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f.rotulo,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '${f.quantidade} pagto(s) • ${f.prazo}',
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.45),
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        formato.format(f.bruto),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'taxa ${formato.format(f.taxa)} • líq ${formato.format(f.liquido)}',
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.45),
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildCardPerdas(DreResultado dre, List<PerdaItem> perdas,
      {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final total = perdas.fold<double>(0, (s, p) => s + p.valor);
    final unidades = perdas.fold<double>(0, (s, p) => s + p.quantidade);
    final percentual =
        dre.receitaBruta > 0 ? (total / dre.receitaBruta) * 100 : 0.0;
    final motivos = dre.perdasPorMotivo.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return _cardGerencial(
      titulo: 'Perdas e quebras',
      subtitulo:
          'Quebra, perda, vencimento e consumo interno • $_tituloCard(chave)',
      icone: Icons.report_problem,
      cor: Colors.redAccent,
      filtroChave: chave,
      acao: _acoesExportacao(() => DashRelatorio(
        titulo: 'Perdas e quebras',
        subtitulo: _tituloCard(chave),
        secoes: [
          DashSecao('Totais', ['Indicador', 'Valor'], [
            ['Total perdido', formato.format(total)],
            ['% da receita', '${percentual.toStringAsFixed(2)}%'],
            ['Unidades perdidas', unidades.toStringAsFixed(2)],
          ]),
          DashSecao('Por motivo', ['Motivo', 'Valor'], [
            for (final m in motivos) [m.key, formato.format(m.value)],
          ]),
          DashSecao(
            'Produtos com mais perda',
            ['Produto', 'Motivo', 'Unidades', 'Custo perdido'],
            [
              for (final p in perdas)
                [
                  p.produtoNome,
                  p.motivo,
                  p.quantidade.toStringAsFixed(2),
                  formato.format(p.valor),
                ],
            ],
          ),
        ],
      )),
      children: [
        Row(
          children: [
            Expanded(
              child: _buildStatItem(
                  'Total perdido', formato.format(total), Colors.red),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildStatItem(
                  '% da receita', '${percentual.toStringAsFixed(2)}%',
                  percentual > 2 ? Colors.red : Colors.amber),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (perdas.isEmpty)
          Text(
            'Nenhuma perda registrada no período.',
            style: TextStyle(color: Colors.white.withOpacity(0.5), fontSize: 11),
          )
        else ...[
          Text(
            '${unidades.toStringAsFixed(2)} unidades perdidas',
            style: TextStyle(color: Colors.white.withOpacity(0.5), fontSize: 11),
          ),
          const SizedBox(height: 8),
          for (final m in motivos)
            _linhaDre(m.key, formato.format(m.value), Colors.redAccent),
          const SizedBox(height: 10),
          Text(
            'PRODUTOS COM MAIS PERDA',
            style: TextStyle(
              color: Colors.white.withOpacity(0.5),
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          for (final p in perdas.take(5))
            _linhaDre(
              '${p.produtoNome} (${p.motivo})',
              formato.format(p.valor),
              Colors.white70,
            ),
        ],
      ],
    );
  }

  static const TextStyle _estiloCabecalhoTabela = TextStyle(
    fontSize: 9,
    color: Colors.white38,
    fontWeight: FontWeight.bold,
  );

  /// CSV do mesmo conteúdo do PDF, com decimais e ponto e vírgula no padrão
  /// brasileiro (abre direto no Excel).
  Future<void> _exportarCsvDre(
    DreResultado dre,
    FluxoProjetado fluxo,
    List<PerdaItem> perdas,
  ) async {
    String n(double v) => v.toStringAsFixed(2).replaceAll('.', ',');
    String limpar(String? texto) => (texto ?? '')
        .replaceAll('\n', ' ')
        .replaceAll(';', ',')
        .trim();
    final df = DateFormat('dd/MM/yyyy');
    final buffer = StringBuffer();

    buffer.writeln('DRE GERENCIAL / FECHAMENTO');
    buffer.writeln('Periodo;${limpar(_tituloPeriodoGerencial)}');
    buffer.writeln('Emitido em;${df.format(DateTime.now())}');
    buffer.writeln();

    buffer.writeln('INDICADOR;VALOR');
    buffer.writeln('Receita de vendas (PDV/balcao);${n(dre.receitaVendas)}');
    buffer.writeln('Receita de pedidos;${n(dre.receitaPedidos)}');
    buffer.writeln('Receita bruta;${n(dre.receitaBruta)}');
    buffer.writeln('CMV;${n(dre.cmv)}');
    buffer.writeln('Lucro bruto;${n(dre.lucroBruto)}');
    buffer.writeln('Margem bruta (%);${n(dre.margemBruta)}');
    buffer.writeln('Taxas de cartao/maquininha;${n(dre.taxas)}');
    buffer.writeln('Comissoes;${n(dre.comissoes)}');
    buffer.writeln('Perdas, quebras e consumo interno;${n(dre.perdas)}');
    buffer.writeln('Resultado antes das despesas;${n(dre.resultadoAntesDespesas)}');
    buffer.writeln('Margem de contribuicao (%);${n(dre.margemContribuicao)}');
    buffer.writeln('Despesas pagas;${n(dre.despesas)}');
    buffer.writeln('Lucro liquido;${n(dre.lucroLiquido)}');
    buffer.writeln('Margem liquida (%);${n(dre.margemLiquida)}');
    buffer.writeln('Ponto de equilibrio;${n(dre.pontoEquilibrio)}');
    buffer.writeln();

    buffer.writeln('DESPESAS POR CATEGORIA');
    buffer.writeln('Categoria;Valor');
    final despesas = dre.despesasPorCategoria.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in despesas) {
      buffer.writeln('${limpar(e.key)};${n(e.value)}');
    }
    buffer.writeln();

    buffer.writeln('FORMAS DE PAGAMENTO');
    buffer.writeln('Forma;Quantidade;Bruto;Taxa;Liquido;A receber;Credito');
    for (final f in dre.formas) {
      buffer.writeln(
        '${limpar(f.rotulo)};${f.quantidade};${n(f.bruto)};${n(f.taxa)};'
        '${n(f.liquido)};${n(f.aReceber)};${limpar(f.prazo)}',
      );
    }
    buffer.writeln();

    buffer.writeln('PERDAS POR MOTIVO');
    buffer.writeln('Motivo;Valor');
    final motivos = dre.perdasPorMotivo.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in motivos) {
      buffer.writeln('${limpar(e.key)};${n(e.value)}');
    }
    buffer.writeln();

    buffer.writeln('PRODUTOS COM MAIS PERDA');
    buffer.writeln('Produto;Motivo;Unidades;Custo perdido');
    for (final p in perdas) {
      buffer.writeln(
        '${limpar(p.produtoNome)};${limpar(p.motivo)};'
        '${p.quantidade.toStringAsFixed(2).replaceAll('.', ',')};${n(p.valor)}',
      );
    }
    buffer.writeln();

    buffer.writeln('FLUXO DE CAIXA PROJETADO');
    buffer.writeln('Indicador;Valor');
    buffer.writeln('Saldo hoje;${n(fluxo.saldoHoje)}');
    buffer.writeln('Saldo em 30 dias;${n(fluxo.saldoProjetado(30))}');
    buffer.writeln('Saldo em 60 dias;${n(fluxo.saldoProjetado(60))}');
    buffer.writeln('Saldo em 90 dias;${n(fluxo.saldoProjetado(90))}');
    buffer.writeln();

    buffer.writeln('SEMANA;ENTRADAS;SAIDAS;SALDO ACUMULADO');
    for (final s in fluxo.semanas) {
      buffer.writeln(
        '${df.format(s.inicio)} a ${df.format(s.fim)};'
        '${n(s.entradas)};${n(s.saidas)};${n(s.saldoAcumulado)}',
      );
    }

    final nomeArquivo =
        'DRE_${DateFormat('yyyy_MM_dd').format(DateTime.now())}.csv';
    final bytes = Uint8List.fromList(utf8.encode(buffer.toString()));
    try {
      if (kIsWeb) {
        html_helper.downloadBytes(bytes, nomeArquivo, 'text/csv;charset=utf-8');
      } else {
        final caminho = await FilePicker.platform.saveFile(
          dialogTitle: 'Salvar DRE em CSV',
          fileName: nomeArquivo,
          type: FileType.custom,
          allowedExtensions: ['csv'],
          bytes: bytes,
        );
        if (caminho == null) return; // usuário cancelou
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('CSV do DRE exportado com sucesso!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro ao exportar o CSV: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _exportarPdfDre(
    DreResultado dre,
    FluxoProjetado fluxo,
    List<PerdaItem> perdas,
  ) async {
    setState(() => _gerandoPdfDre = true);
    try {
      final doc = pw.Document();
      final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
      final df = DateFormat('dd/MM/yyyy');
      String m(double v) => formato.format(v);

      pw.Widget secao(String titulo) => pw.Padding(
            padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
            child: pw.Text(
              titulo,
              style:
                  pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
            ),
          );

      pw.Widget linha(String rotulo, String valor, {bool negrito = false}) =>
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 2),
            child: pw.Row(
              children: [
                pw.Expanded(
                  child: pw.Text(
                    rotulo,
                    style: pw.TextStyle(
                      fontSize: negrito ? 10 : 9,
                      fontWeight: negrito
                          ? pw.FontWeight.bold
                          : pw.FontWeight.normal,
                    ),
                  ),
                ),
                pw.Text(
                  valor,
                  style: pw.TextStyle(
                    fontSize: negrito ? 10 : 9,
                    fontWeight:
                        negrito ? pw.FontWeight.bold : pw.FontWeight.normal,
                  ),
                ),
              ],
            ),
          );

      pw.Widget tabela(List<String> cabecalho, List<List<String>> linhas) =>
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey500, width: 0.4),
            children: [
              pw.TableRow(
                decoration: const pw.BoxDecoration(color: PdfColors.grey300),
                children: cabecalho
                    .map((c) => pw.Padding(
                          padding: const pw.EdgeInsets.all(3),
                          child: pw.Text(
                            c,
                            style: pw.TextStyle(
                              fontSize: 8,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ))
                    .toList(),
              ),
              ...linhas.map((l) => pw.TableRow(
                    children: l
                        .map((c) => pw.Padding(
                              padding: const pw.EdgeInsets.all(3),
                              child: pw.Text(c,
                                  style: const pw.TextStyle(fontSize: 8)),
                            ))
                        .toList(),
                  )),
            ],
          );

      final despesas = dre.despesasPorCategoria.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      doc.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(28),
          header: (context) => pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'DRE GERENCIAL / FECHAMENTO',
                style: pw.TextStyle(
                  fontSize: 14,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.SizedBox(height: 2),
              pw.Text(
                'Período: $_tituloPeriodoGerencial  •  '
                'Emitido em ${df.format(DateTime.now())}',
                style: const pw.TextStyle(fontSize: 9),
              ),
              pw.Divider(thickness: 1),
            ],
          ),
          footer: (context) => pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              'Página ${context.pageNumber} de ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 8),
            ),
          ),
          build: (context) => [
            secao('DEMONSTRATIVO DO RESULTADO'),
            linha('Receita de vendas (PDV/balcão)', m(dre.receitaVendas)),
            linha('Receita de pedidos', m(dre.receitaPedidos)),
            linha('RECEITA BRUTA', m(dre.receitaBruta), negrito: true),
            linha('(-) CMV', m(dre.cmv)),
            linha('= LUCRO BRUTO (${dre.margemBruta.toStringAsFixed(1)}%)',
                m(dre.lucroBruto),
                negrito: true),
            linha('(-) Taxas de cartão/maquininha', m(dre.taxas)),
            linha('(-) Comissões', m(dre.comissoes)),
            linha('(-) Perdas, quebras e consumo interno', m(dre.perdas)),
            linha(
              '= RESULTADO ANTES DAS DESPESAS '
              '(${dre.margemContribuicao.toStringAsFixed(1)}%)',
              m(dre.resultadoAntesDespesas),
              negrito: true,
            ),
            for (final e in despesas) linha('(-) ${e.key}', m(e.value)),
            linha('(-) TOTAL DE DESPESAS', m(dre.despesas), negrito: true),
            pw.Divider(thickness: 0.8),
            linha(
              '= LUCRO LÍQUIDO (margem ${dre.margemLiquida.toStringAsFixed(1)}%)',
              m(dre.lucroLiquido),
              negrito: true,
            ),
            linha('Ponto de equilíbrio do período', m(dre.pontoEquilibrio)),
            secao('PERDAS POR MOTIVO'),
            if (dre.perdasPorMotivo.isEmpty)
              pw.Text('Nenhuma perda registrada no período.',
                  style: const pw.TextStyle(fontSize: 9))
            else
              ...(dre.perdasPorMotivo.entries.toList()
                    ..sort((a, b) => b.value.compareTo(a.value)))
                  .map((e) => linha(e.key, m(e.value))),
            secao('FORMAS DE PAGAMENTO'),
            if (dre.formas.isEmpty)
              pw.Text('Nenhum pagamento no período.',
                  style: const pw.TextStyle(fontSize: 9))
            else
              tabela(
                [
                  'Forma',
                  'Qtde',
                  'Bruto',
                  'Taxa',
                  'Líquido',
                  'A receber',
                  'Crédito'
                ],
                dre.formas
                    .map((f) => [
                          f.rotulo,
                          f.quantidade.toString(),
                          m(f.bruto),
                          m(f.taxa),
                          m(f.liquido),
                          m(f.aReceber),
                          f.prazo,
                        ])
                    .toList(),
              ),
            secao('FLUXO DE CAIXA PROJETADO'),
            linha('Saldo hoje', m(fluxo.saldoHoje)),
            linha('Saldo projetado em 30 dias', m(fluxo.saldoProjetado(30))),
            linha('Saldo projetado em 60 dias', m(fluxo.saldoProjetado(60))),
            linha('Saldo projetado em 90 dias', m(fluxo.saldoProjetado(90))),
            pw.SizedBox(height: 6),
            tabela(
              ['Semana', 'Entradas', 'Saídas', 'Saldo acumulado'],
              fluxo.semanas
                  .map((s) => [
                        '${df.format(s.inicio)} a ${df.format(s.fim)}',
                        m(s.entradas),
                        m(s.saidas),
                        m(s.saldoAcumulado),
                      ])
                  .toList(),
            ),
            if (perdas.isNotEmpty) ...[
              secao('PRODUTOS COM MAIS PERDA'),
              tabela(
                ['Produto', 'Motivo', 'Unidades', 'Custo perdido'],
                perdas
                    .take(15)
                    .map((p) => [
                          p.produtoNome,
                          p.motivo,
                          p.quantidade.toStringAsFixed(2),
                          m(p.valor),
                        ])
                    .toList(),
              ),
            ],
          ],
        ),
      );

      await Printing.sharePdf(
        bytes: await doc.save(),
        filename: 'DRE_${DateFormat('yyyy_MM').format(DateTime.now())}.pdf',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro ao gerar o PDF: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _gerandoPdfDre = false);
    }
  }

  Widget _buildCardLucroDre(Map<String, double> totais, {required String chave}) {
    final formato = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final receita = totais['receita'] ?? 0;
    final custo = totais['custo'] ?? 0;
    final lucro = totais['lucro'] ?? 0;
    final margem = totais['margem'] ?? 0;
    final corLucro = lucro >= 0 ? Colors.green : Colors.red;

    return Card(
      color: const Color(0xFF1E1E2E).withOpacity(0.8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.teal.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.insights, color: Colors.teal, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Lucro / DRE',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'Receita das vendas (PDV/mesas) menos o custo dos produtos ${_labelCard(chave)}',
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.6),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                _filtroCardAcao(chave),
                _acoesExportacao(() => DashRelatorio(
                  titulo: 'Lucro / DRE ${_labelCard(chave)}',
                  subtitulo: _tituloCard(chave),
                  secoes: [
                    DashSecao('Indicador', ['Indicador', 'Valor'], [
                      ['Receita bruta', formato.format(receita)],
                      ['Custo (CMV)', formato.format(custo)],
                      ['Lucro bruto', formato.format(lucro)],
                      ['Margem bruta', '${margem.toStringAsFixed(1)}%'],
                    ]),
                  ],
                )),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: _buildStatItem('Receita Bruta', formato.format(receita), Colors.blue),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _buildStatItem('Custo (CMV)', formato.format(custo), Colors.orange),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _buildStatItem('Lucro Bruto', formato.format(lucro), corLucro),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _buildStatItem('Margem Bruta', '${margem.toStringAsFixed(1)}%', Colors.purple),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // DRE simplificado
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.05),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withOpacity(0.1)),
              ),
              child: Column(
                children: [
                  _linhaDre('Receita Bruta', formato.format(receita), Colors.white),
                  _linhaDre('(-) Custo das Vendas (CMV)', formato.format(custo), Colors.orange),
                  const Divider(color: Colors.white24, height: 16),
                  _linhaDre('= LUCRO BRUTO', formato.format(lucro), corLucro, bold: true),
                  _linhaDre('Margem Bruta', '${margem.toStringAsFixed(1)}%', Colors.purple),
                ],
              ),
            ),
            const SizedBox(height: 16),

            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const RelatorioLucroPage()),
                  );
                },
                icon: const Icon(Icons.open_in_new),
                label: const Text('VER RELATÓRIO COMPLETO (RANKINGS + CSV)'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.tealAccent,
                  side: BorderSide(color: Colors.tealAccent.withOpacity(0.5)),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _linhaDre(String rotulo, String valor, Color cor, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            rotulo,
            style: TextStyle(
              color: cor,
              fontWeight: bold ? FontWeight.bold : FontWeight.w500,
              fontSize: bold ? 15 : 13,
            ),
          ),
          Text(
            valor,
            style: TextStyle(
              color: cor,
              fontWeight: bold ? FontWeight.bold : FontWeight.w600,
              fontSize: bold ? 15 : 13,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInventoryAlert() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [Colors.amber.shade900, Colors.orange.shade800],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.orange.withOpacity(0.3),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          children: [
            Row(
              children: [
                const Icon(Icons.assignment_turned_in, color: Colors.white, size: 32),
                const SizedBox(width: 16),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Inventário de Fim de Ano',
                        style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Hoje é um dia importante para a sua contabilidade! Gere o Registro de Inventário para o fechamento do ano.',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  onPressed: () async {
                    final dataService = Provider.of<DataService>(context, listen: false);
                    final ativos = dataService.produtos.where((p) => p.estoque > 0).toList();
                    if (ativos.isEmpty) {
                       ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nenhum produto com estoque ativo')));
                       return;
                    }
                    try {
                      final caminho = await ExcelExportService.exportarInventarioContabilidade(ativos);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text('✓ Inventário salvo em:\n${caminho ?? "downloads"}'),
                        duration: const Duration(seconds: 6),
                      ));
                    } catch (e) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('❌ Erro ao gerar inventário: $e')),
                      );
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.orange.shade900,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.description),
                  label: const Text('GERAR ESTOQUE ATUAL', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                if (DateTime.now().month == 1) // Se for Janeiro, oferecer o de 31/12 do ano anterior
                  ElevatedButton.icon(
                    onPressed: () async {
                      final dataService = Provider.of<DataService>(context, listen: false);
                      final dataAlvo = DateTime(DateTime.now().year - 1, 12, 31);
                      try {
                        final caminho = await ExcelExportService.exportarInventarioRetroativo(
                            dataService.produtos, dataService.estoqueHistorico, dataAlvo);
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text('✓ Inventário retroativo salvo em:\n${caminho ?? "downloads"}'),
                          duration: const Duration(seconds: 6),
                        ));
                      } catch (e) {
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('❌ Erro ao gerar inventário: $e')),
                        );
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white.withOpacity(0.9),
                      foregroundColor: Colors.blue.shade900,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.history),
                    label: const Text('GERAR RETROATIVO (31/12)', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

