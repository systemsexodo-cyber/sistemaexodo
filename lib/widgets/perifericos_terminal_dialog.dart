import 'package:flutter/material.dart';
import '../models/empresa.dart';
import '../services/impressao_service.dart';
import '../services/balanca_service.dart';

/// Diálogo de periféricos DESTE terminal (máquina local).
///
/// - Impressora padrão do terminal — salva localmente (SharedPreferences da
///   máquina), individual por máquina. Não altera a configuração da empresa.
/// - Balança (porta COM, baud rate, modo simulação) — também local por máquina.
///
/// Tudo o que é alterado aqui fica salvo APENAS nesta máquina e NÃO afeta os
/// outros PDVs. As configurações gerais da empresa continuam no Portal.
class PerifericosTerminalDialog extends StatefulWidget {
  final Empresa? empresa;

  const PerifericosTerminalDialog({super.key, this.empresa});

  @override
  State<PerifericosTerminalDialog> createState() => _PerifericosTerminalDialogState();
}

class _PerifericosTerminalDialogState extends State<PerifericosTerminalDialog> {
  bool _carregando = true;
  String? _impressoraAtual;
  int _totalImpressoras = 0;

  // Balança
  Map<String, dynamic> _configBalanca = {};
  List<String> _portasCOM = [];
  bool _balancaAtiva = false;
  String _portaSelecionada = 'COM1';
  int _baudRate = 9600;
  bool _usarMock = true;
  double _pesoMock = 1.5;
  bool _testandoBalanca = false;
  bool _detectandoVelocidade = false;
  String _protocolo = 'auto';
  // Ajustes de linha serial e casas decimais (o que vai para a porta).
  String _paridade = 'None';
  int _dataBits = 8;
  int _stopBits = 1;
  int _casasDecimais = 3;

  static const List<int> _baudRates = [2400, 4800, 9600, 19200, 38400, 57600, 115200];

  /// Velocidades mostradas no dropdown. A velocidade gravada entra na lista
  /// quando não estiver nela: um valor antigo (1200, por exemplo) faria o
  /// DropdownButtonFormField quebrar por não ter item para o valor inicial.
  final List<int> _opcoesBaud = List<int>.of(_baudRates);

  /// Protocolo de pesagem: define como o app pede e interpreta o peso.
  static const Map<String, String> _protocolos = {
    'auto': 'Automático (reconhece o quadro)',
    'prt2': 'Toledo PRT2 (ENQ/contínuo, 6 dígitos)',
    'prt3': 'Toledo PRT3 / Prix 3 Fit (ENQ, 5 dígitos)',
    'toledo_a': 'Toledo Protocolo A (impressão, peso+tara)',
    'filizola': 'Filizola (ENQ, 5 dígitos)',
    'generico': 'Genérico (envio contínuo em texto)',
  };

  /// Ajustes de série recomendados por protocolo (a balança tem que estar
  /// configurada igual).
  static const Map<String, String> _dicasProtocolo = {
    'auto': 'PRT2/PRT3/Filizola: ENQ. Genérico: envio contínuo.',
    'prt2': 'Toledo PRT2: 9600, 8 bits, sem paridade, 1 stop. Não transmite em zero.',
    'prt3': 'Prix 3 Fit: na balança C14 = Prt3, C16 = d, 8 bits, paridade nEn; '
        'C15 igual ao Baud Rate escolhido aqui (de fábrica ela vem em 2400).',
    'toledo_a': 'Protocolo A: 7 ou 8 bits, paridade par (na maioria), 1 stop.',
    'filizola': 'Filizola: 9600, 8 bits, sem paridade, 1 stop.',
    'generico': 'Balança enviando texto contínuo com vírgula (ex.: 1,540 kg).',
  };

  /// Nomes antigos salvos ("toledo") continuam válidos.
  static String _normalizarProtocolo(String valor) =>
      BalancaService.protocoloNormalizado(valor);

  static const Map<String, String> _rotulosParidade = {
    'None': 'None (sem paridade)',
    'Even': 'Even (par)',
    'Odd': 'Odd (ímpar)',
    'Mark': 'Mark (sempre 1)',
    'Space': 'Space (sempre 0)',
  };

  @override
  void initState() {
    super.initState();
    _carregarDados();
  }

  Future<void> _carregarDados() async {
    try {
      final impressora = await ImpressaoService.getUltimaImpressora(
        empresaId: widget.empresa?.id,
      );
      final impressoras = await ImpressaoService.listarImpressoras();
      final balanca = BalancaService();
      final config = await balanca.obterConfiguracao();
      final portas = await balanca.listarPortasCOM();

      if (!mounted) return;
      setState(() {
        _impressoraAtual = (impressora != null && impressora.isNotEmpty)
            ? impressora
            : (widget.empresa?.configuracoes?['impressoraSelecionada'] as String?)?.trim();
        _totalImpressoras = impressoras.length;
        _configBalanca = config;
        _balancaAtiva = config['ativo'] == true;
        _portaSelecionada = (config['porta']?.toString() ?? 'COM1');
        final baudRaw = config['baudRate'];
        _baudRate = baudRaw is int
            ? baudRaw
            : (int.tryParse(baudRaw?.toString() ?? '9600') ?? 9600);
        _usarMock = config['usarMock'] == true;
        _pesoMock = double.tryParse(config['pesoMock']?.toString() ?? '1.5') ?? 1.5;
        _protocolo = _normalizarProtocolo(
          (config['protocolo'] ?? 'auto').toString(),
        );
        _paridade = BalancaService.paridadeNormalizada(
          (config['paridade'] ?? 'None').toString(),
        );
        _dataBits = (config['dataBits'] as num?)?.toInt() ?? 8;
        _stopBits = (config['stopBits'] as num?)?.toInt() ?? 1;
        _casasDecimais = (config['casasDecimais'] as num?)?.toInt() ?? 3;
        if (!_opcoesBaud.contains(_baudRate)) {
          _opcoesBaud
            ..add(_baudRate)
            ..sort();
        }
        _portasCOM = portas;
        if (!_portasCOM.contains(_portaSelecionada)) {
          _portasCOM.insert(0, _portaSelecionada);
        }
      });
    } finally {
      if (mounted) setState(() => _carregando = false);
    }
  }

  Future<void> _trocarImpressora() async {
    final escolhida = await ImpressaoService.exibirDialogoSelecaoImpressora(
      context,
      empresa: widget.empresa,
      somenteLocal: true, // a escolha fica APENAS nesta máquina
    );
    if (escolhida != null && mounted) {
      setState(() => _impressoraAtual = escolhida);
      _mostrarSnack('✓ Impressora deste terminal: $escolhida', Colors.green);
    }
  }

  Future<void> _testarImpressora() async {
    final nome = _impressoraAtual;
    if (nome == null || nome.isEmpty) {
      _mostrarSnack('Selecione uma impressora primeiro', Colors.orange);
      return;
    }
    final ok = await ImpressaoService.testarImpressora(nome, empresa: widget.empresa);
    if (mounted) {
      _mostrarSnack(
        ok ? '✓ Teste enviado para: $nome' : '✗ Falha ao testar: $nome',
        ok ? Colors.green : Colors.redAccent,
      );
    }
  }

  Future<void> _testarBalanca() async {
    setState(() => _testandoBalanca = true);
    // Usa o que está na tela (porta/velocidade/protocolo/simulador) e não a
    // configuração já gravada, senão o teste respondia pela configuração
    // antiga até alguém clicar em Salvar.
    final res = await BalancaService().lerPeso(
      portaOverride: _portaSelecionada,
      baudRateOverride: _baudRate,
      protocoloOverride: _protocolo,
      paridadeOverride: _paridade,
      dataBitsOverride: _dataBits,
      stopBitsOverride: _stopBits,
      casasDecimaisOverride: _casasDecimais,
      usarMockOverride: _usarMock,
      pesoMockOverride: _pesoMock,
    );
    if (!mounted) return;
    setState(() => _testandoBalanca = false);
    final erro = res['erro'] as String?;
    final peso = (res['peso'] as num?)?.toDouble();
    final simulado = res['simulado'] == true;
    final bruto = res['bruto'] as String?;
    final ms = res['ms'];
    final detalhe = [
      if (ms != null) '${ms}ms',
      if (bruto != null && bruto.isNotEmpty) 'quadro: $bruto',
    ].join(' | ');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Resultado da Balança', style: TextStyle(color: Colors.white)),
        content: Text(
          erro != null
              ? '$erro${detalhe.isEmpty ? '' : '\n\n$detalhe'}'
              : 'Peso lido: '
                  '${peso == null ? '-' : BalancaService.formatarPesoKg(peso)} kg'
                  '${simulado ? ' (modo simulado)' : ''}'
                  '${detalhe.isEmpty ? '' : '\n\n$detalhe'}',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Fechar', style: TextStyle(color: Colors.blueAccent)),
          ),
        ],
      ),
    );
  }

  Future<void> _detectarVelocidade() async {
    setState(() => _detectandoVelocidade = true);
    final res = await BalancaService().detectarVelocidade(
      portaOverride: _portaSelecionada,
      protocoloOverride: _protocolo,
      paridadeOverride: _paridade,
      dataBitsOverride: _dataBits,
      stopBitsOverride: _stopBits,
      casasDecimaisOverride: _casasDecimais,
      usarMockOverride: _usarMock,
    );
    if (!mounted) return;
    setState(() => _detectandoVelocidade = false);
    final baud = (res['baudRate'] as num?)?.toInt();
    if (baud == null) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E2E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Balança não respondeu', style: TextStyle(color: Colors.white)),
          content: Text(
            '${res['erro'] ?? 'Nenhuma velocidade respondeu.'}',
            style: const TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Fechar', style: TextStyle(color: Colors.blueAccent)),
            ),
          ],
        ),
      );
      return;
    }
    final peso = (res['peso'] as num?)?.toDouble() ?? 0;
    setState(() => _baudRate = baud);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Balança encontrada', style: TextStyle(color: Colors.white)),
        content: Text(
          'Respondeu em $baud baud, peso '
          '${BalancaService.formatarPesoKg(peso)} kg.\n\n'
          'A velocidade já foi selecionada aqui — clique em SALVAR para gravar '
          'nesta máquina.',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK', style: TextStyle(color: Colors.tealAccent)),
          ),
        ],
      ),
    );
  }

  Future<void> _salvarBalanca() async {
    final novaConfig = Map<String, dynamic>.from(_configBalanca);
    novaConfig['ativo'] = _balancaAtiva;
    novaConfig['porta'] = _portaSelecionada;
    novaConfig['baudRate'] = _baudRate;
    novaConfig['usarMock'] = _usarMock;
    novaConfig['pesoMock'] = _pesoMock;
    novaConfig['protocolo'] = _protocolo;
    novaConfig['paridade'] = _paridade;
    novaConfig['dataBits'] = _dataBits;
    novaConfig['stopBits'] = _stopBits;
    novaConfig['casasDecimais'] = _casasDecimais;
    final ok = await BalancaService().salvarConfiguracao(novaConfig);
    if (mounted) {
      _mostrarSnack(
        ok
            ? '✓ Configurações da balança salvas (somente nesta máquina)'
            : '✗ Não consegui gravar a configuração da balança. Tente novamente.',
        ok ? Colors.green : Colors.redAccent,
      );
    }
  }

  void _mostrarSnack(String msg, Color cor) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: cor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF1E1E2E),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.all(24),
        child: _carregando
            ? const SizedBox(
                height: 220,
                child: Center(child: CircularProgressIndicator(color: Colors.blueAccent)),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _cabecalho(),
                    const SizedBox(height: 14),
                    _infoLocal(),
                    const SizedBox(height: 18),
                    _secaoImpressora(),
                    const SizedBox(height: 22),
                    _secaoBalanca(),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Fechar', style: TextStyle(color: Colors.white60)),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          onPressed: _salvarBalanca,
                          icon: const Icon(Icons.check, size: 18),
                          label: const Text('Salvar'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blueAccent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _cabecalho() {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.blueAccent.withOpacity(0.2),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.settings_input_component, color: Colors.blueAccent, size: 28),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              Text(
                'Periféricos deste Terminal',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 2),
              Text(
                'Configure a impressora e a balança DESTA máquina',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.refresh, color: Colors.white70),
          tooltip: 'Recarregar periféricos',
          onPressed: _carregarDados,
        ),
      ],
    );
  }

  Widget _infoLocal() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.amber.withOpacity(0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: Colors.amber, size: 20),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Estas configurações ficam salvas APENAS nesta máquina (PDV). '
              'Mudar aqui não afeta as outras máquinas. As configurações gerais '
              'da empresa continuam sendo feitas no Portal.',
              style: TextStyle(color: Colors.amber.shade100, fontSize: 12, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  Widget _secaoImpressora() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.print_rounded, color: Colors.blueAccent, size: 20),
            const SizedBox(width: 8),
            const Text(
              'Impressora',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            if (_totalImpressoras > 0)
              Text(
                '$_totalImpressoras no Windows',
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.05),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.white12),
          ),
          child: Row(
            children: [
              const Icon(Icons.print, color: Colors.white38, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Impressora padrão deste terminal',
                      style: TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (_impressoraAtual != null && _impressoraAtual!.isNotEmpty)
                          ? _impressoraAtual!
                          : 'Nenhuma configurada (usará a padrão da empresa)',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _trocarImpressora,
                child: const Text('Trocar', style: TextStyle(color: Colors.blueAccent)),
              ),
              const SizedBox(width: 4),
              OutlinedButton.icon(
                onPressed: _testarImpressora,
                icon: const Icon(Icons.play_arrow, size: 16),
                label: const Text('Testar'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.greenAccent,
                  side: BorderSide(color: Colors.greenAccent.withOpacity(0.5)),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _secaoBalanca() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.monitor_weight_outlined, color: Colors.tealAccent, size: 20),
            const SizedBox(width: 8),
            const Text(
              'Balança',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            Switch(
              value: _balancaAtiva,
              activeColor: Colors.tealAccent,
              onChanged: (v) => setState(() => _balancaAtiva = v),
            ),
          ],
        ),
        if (_balancaAtiva) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _dropdownPorta(),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _dropdownBaud(),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _dropdownProtocolo(),
          _ajudaProtocolo(),
          const SizedBox(height: 10),
          _secaoSerie(),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: CheckboxListTile(
                  title: const Text(
                    'Modo simulado',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  subtitle: const Text(
                    'Sem balança física conectada',
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                  value: _usarMock,
                  activeColor: Colors.tealAccent,
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  onChanged: (v) => setState(() => _usarMock = v ?? true),
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: _testandoBalanca ? null : _testarBalanca,
                icon: _testandoBalanca
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.tealAccent),
                      )
                    : const Icon(Icons.play_arrow, size: 16),
                label: Text(_testandoBalanca ? 'Lendo...' : 'Testar'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.tealAccent,
                  side: BorderSide(color: Colors.tealAccent.withOpacity(0.5)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _detectandoVelocidade ? null : _detectarVelocidade,
              icon: _detectandoVelocidade
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.amberAccent,
                      ),
                    )
                  : const Icon(Icons.search, size: 16),
              label: Text(
                _detectandoVelocidade
                    ? 'Procurando a balança...'
                    : 'Detectar velocidade (se o peso vier ilegível)',
                style: const TextStyle(fontSize: 11),
              ),
              style: TextButton.styleFrom(foregroundColor: Colors.amberAccent),
            ),
          ),
        ],
      ],
    );
  }

  Widget _dropdownPorta() {
    return DropdownButtonFormField<String>(
      initialValue: _portaSelecionada,
      dropdownColor: const Color(0xFF2A2D3E),
      style: const TextStyle(color: Colors.white, fontSize: 13),
      decoration: InputDecoration(
        labelText: 'Porta COM',
        labelStyle: const TextStyle(color: Colors.white54, fontSize: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      items: _portasCOM
          .map((p) => DropdownMenuItem(value: p, child: Text(p)))
          .toList(),
      onChanged: (v) {
        if (v != null) setState(() => _portaSelecionada = v);
      },
    );
  }

  Widget _dropdownProtocolo() {
    return DropdownButtonFormField<String>(
      initialValue: _protocolo,
      dropdownColor: const Color(0xFF2A2D3E),
      style: const TextStyle(color: Colors.white, fontSize: 13),
      decoration: InputDecoration(
        labelText: 'Protocolo de pesagem',
        labelStyle: const TextStyle(color: Colors.white54, fontSize: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      items: _protocolos.entries
          .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
          .toList(),
      onChanged: (v) {
        if (v == null) return;
        // Trocar o protocolo traz o preset de série dele (o operador ainda
        // pode ajustar cada campo e salvar do jeito que a balança está).
        setState(() {
          _protocolo = v;
          _aplicarPreset(_protocolo);
        });
      },
    );
  }

  /// Aplica os ajustes de série/casas do protocolo (sem SnackBar).
  void _aplicarPreset(String protocolo) {
    final preset = BalancaService.presetSerie(protocolo);
    _dataBits = preset['dataBits'] as int;
    _paridade = preset['paridade'] as String;
    _stopBits = preset['stopBits'] as int;
    _casasDecimais = preset['casasDecimais'] as int;
  }

  /// Ajustes de linha serial: sem eles uma balança 7-E-1 devolvia lixo.
  Widget _secaoSerie() {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.03),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Avançado (linha serial)',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  setState(() => _aplicarPreset(_protocolo));
                  _mostrarSnack(
                    'Preset de ${_protocolos[_protocolo] ?? _protocolo} aplicado',
                    Colors.tealAccent,
                  );
                },
                child: const Text(
                  'Preset do protocolo',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: _dropdownSerie<String>(
                  label: 'Paridade',
                  valor: _paridade,
                  opcoes: const ['None', 'Even', 'Odd', 'Mark', 'Space'],
                  rotulo: (p) => _rotulosParidade[p] ?? p,
                  onChanged: (v) => setState(() => _paridade = v),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _dropdownSerie<int>(
                  label: 'Bits de dados',
                  valor: _dataBits,
                  opcoes: const [7, 8],
                  rotulo: (b) => '$b bits',
                  onChanged: (v) => setState(() => _dataBits = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _dropdownSerie<int>(
                  label: 'Stop bits',
                  valor: _stopBits,
                  opcoes: const [1, 2],
                  rotulo: (s) => '$s',
                  onChanged: (v) => setState(() => _stopBits = v),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _dropdownSerie<int>(
                  label: 'Casas decimais',
                  valor: _casasDecimais,
                  opcoes: const [0, 1, 2, 3],
                  rotulo: (c) => c == 0 ? '0 (gramas)' : '$c',
                  onChanged: (v) => setState(() => _casasDecimais = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Precisa ser igual ao que está configurado na balança. Casas '
            'decimais: com 3, o quadro "01540" vira 1,540 kg; com 0, vira 1540 kg.',
            style: TextStyle(color: Colors.white38, fontSize: 11, height: 1.3),
          ),
        ],
      ),
    );
  }

  Widget _dropdownSerie<T>({
    required String label,
    required T valor,
    required List<T> opcoes,
    required String Function(T) rotulo,
    required ValueChanged<T> onChanged,
  }) {
    return DropdownButtonFormField<T>(
      // A key amarra o campo ao valor atual: aplicar um preset pelo
      // protocolo precisa redesenhar a seleção, não só o estado interno.
      key: ValueKey('serie-$label-$valor'),
      initialValue: valor,
      isDense: true,
      dropdownColor: const Color(0xFF2A2D3E),
      style: const TextStyle(color: Colors.white, fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: Colors.white54, fontSize: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      items: opcoes
          .map((o) => DropdownMenuItem(value: o, child: Text(rotulo(o))))
          .toList(),
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }

  /// Linha de ajuda do protocolo escolhido.
  Widget _ajudaProtocolo() {
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Text(
        _dicasProtocolo[_protocolo] ?? '',
        style: const TextStyle(color: Colors.white38, fontSize: 11, height: 1.3),
      ),
    );
  }

  Widget _dropdownBaud() {
    return DropdownButtonFormField<int>(
      initialValue: _baudRate,
      dropdownColor: const Color(0xFF2A2D3E),
      style: const TextStyle(color: Colors.white, fontSize: 13),
      decoration: InputDecoration(
        labelText: 'Baud Rate',
        labelStyle: const TextStyle(color: Colors.white54, fontSize: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Colors.white12),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      items: _opcoesBaud
          .map((b) => DropdownMenuItem(value: b, child: Text('$b')))
          .toList(),
      onChanged: (v) {
        if (v != null) setState(() => _baudRate = v);
      },
    );
  }
}
