import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/codigos_servico_lc116.dart';
import '../models/nfse.dart';
import '../models/servico_realizado.dart';
import '../services/data_service.dart';
import '../services/nfse_pdf_service.dart';
import '../services/nfse_service.dart';
import '../theme.dart';

/// Tela de emissão de Nota Fiscal de Serviço Eletrônica (NFS-e).
///
/// Abre a partir de um [ServicoRealizado] já recebido (quitado).
/// Prepara os dados da nota, calcula o ISS e transmite via Bridge Local
/// (Certificado A1 -> SEFIN Nacional) ou Focus NFe.
class EmitirNfsePage extends StatefulWidget {
  final ServicoRealizado servico;

  const EmitirNfsePage({super.key, required this.servico});

  @override
  State<EmitirNfsePage> createState() => _EmitirNfsePageState();
}

class _EmitirNfsePageState extends State<EmitirNfsePage> {
  final _formKey = GlobalKey<FormState>();

  final _codigoServicoController = TextEditingController();
  final _descricaoServicoController = TextEditingController();
  final _aliquotaIssController = TextEditingController(text: '5,00');
  final _nomeTomadorController = TextEditingController();
  final _cpfCnpjTomadorController = TextEditingController();

  bool _issRetido = false;
  bool _enviando = false;
  String? _erro;
  NfseEmitResult? _resultado;
  String? _descricaoCodigoSelecionado;

  /// Nota autorizada nesta sessão - permite abrir o DANFSE sem voltar pra
  /// listagem.
  Nfse? _nfseAutorizada;

  final _moeda = NumberFormat.currency(
    locale: 'pt_BR',
    symbol: 'R\$',
    decimalDigits: 2,
  );

  @override
  void initState() {
    super.initState();
    final existente = widget.servico.nfse;
    final descPadrao = widget.servico.observacoes?.trim().isNotEmpty == true
        ? widget.servico.observacoes!.trim()
        : widget.servico.servicos.map((s) => s.descricao).join('; ');

    _codigoServicoController.text = existente?.codigoServico ?? '';
    _descricaoServicoController.text =
        (existente?.descricaoServico.isNotEmpty ?? false)
            ? existente!.descricaoServico
            : descPadrao;
    if (existente != null && existente.aliquotaIss > 0) {
      _aliquotaIssController.text =
          existente.aliquotaIss.toStringAsFixed(2).replaceAll('.', ',');
    }

    final dataService = Provider.of<DataService>(context, listen: false);
    final empresa = dataService.empresaAtual;
    if (empresa != null) {
      final nfseService = NfseService(dataService: dataService, empresa: empresa);
      final cliente = nfseService.buscarClienteDoServico(widget.servico);
      _nomeTomadorController.text = existente?.nomeTomador.isNotEmpty == true
          ? existente!.nomeTomador
          : (widget.servico.clienteNome ?? cliente?.nome ?? 'Consumidor final');
      _cpfCnpjTomadorController.text =
          existente?.cpfCnpjTomador.isNotEmpty == true
              ? existente!.cpfCnpjTomador
              : (cliente?.cpfCnpj ?? '');
    } else {
      _nomeTomadorController.text =
          widget.servico.clienteNome ?? 'Consumidor final';
    }

    _atualizarDescricaoCodigo();
    _carregarPreferenciasCodigo();
  }

  Future<void> _carregarPreferenciasCodigo() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      if (_codigoServicoController.text.trim().isEmpty) {
        final ultimoCod = prefs.getString('nfse_ultimo_codigo_servico') ?? '';
        if (ultimoCod.isNotEmpty) {
          setState(() {
            _codigoServicoController.text = ultimoCod;
            _atualizarDescricaoCodigo();
          });
        }
      }
      if (widget.servico.nfse == null) {
        final ultimaAliq = prefs.getString('nfse_ultima_aliquota_iss');
        if (ultimaAliq != null && ultimaAliq.isNotEmpty) {
          setState(() {
            _aliquotaIssController.text = ultimaAliq;
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _salvarPreferenciasCodigo() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cod = _codigoServicoController.text.trim();
      final aliq = _aliquotaIssController.text.trim();
      if (cod.isNotEmpty) {
        await prefs.setString('nfse_ultimo_codigo_servico', cod);
      }
      if (aliq.isNotEmpty) {
        await prefs.setString('nfse_ultima_aliquota_iss', aliq);
      }
    } catch (_) {}
  }

  void _atualizarDescricaoCodigo() {
    final digitado =
        _codigoServicoController.text.replaceAll(RegExp(r'[^\d]'), '');
    if (digitado.isEmpty) {
      _descricaoCodigoSelecionado = null;
      return;
    }
    for (final item in codigosServicoLc116) {
      final codDigits = item.codigo.replaceAll('.', '');
      if (digitado == codDigits || digitado == item.cTribNac) {
        _descricaoCodigoSelecionado = item.descricao;
        return;
      }
    }
    _descricaoCodigoSelecionado = null;
  }

  String _normalizarTextoBusca(String s) {
    const comAcento = 'áàâãäéèêëíìîïóòôõöúùûüçñ';
    const semAcento = 'aaaaaeeeeiiiiooooouuuucn';
    var res = s.toLowerCase();
    for (var i = 0; i < comAcento.length; i++) {
      res = res.replaceAll(comAcento[i], semAcento[i]);
    }
    return res;
  }

  Future<void> _abrirSeletorCodigoServico() async {
    final buscaController = TextEditingController();
    final selecionado = await showModalBottomSheet<CodigoServicoLc116>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF181A1B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final termo = _normalizarTextoBusca(buscaController.text.trim());
            final filtrados = termo.isEmpty
                ? codigosServicoLc116
                : codigosServicoLc116.where((item) {
                    final cod = item.codigo.toLowerCase();
                    final ctn = item.cTribNac;
                    final desc = _normalizarTextoBusca(item.descricao);
                    return cod.contains(termo) ||
                        ctn.contains(termo) ||
                        desc.contains(termo);
                  }).toList();

            return SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.78,
              child: Column(
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Selecionar Código do Serviço (LC 116)',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.white70),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      controller: buscaController,
                      autofocus: true,
                      style: const TextStyle(color: Colors.white),
                      onChanged: (_) => setModalState(() {}),
                      decoration: InputDecoration(
                        hintText:
                            'Buscar por palavra (ex: banho, tosa, manutenção, software) ou código...',
                        hintStyle: const TextStyle(
                          color: Colors.white54,
                          fontSize: 13,
                        ),
                        prefixIcon: const Icon(
                          Icons.search,
                          color: Colors.white70,
                        ),
                        suffixIcon: buscaController.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(
                                  Icons.clear,
                                  color: Colors.white54,
                                ),
                                onPressed: () {
                                  buscaController.clear();
                                  setModalState(() {});
                                },
                              )
                            : null,
                        filled: true,
                        fillColor: const Color(0xFF232629),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtrados.isEmpty
                        ? const Center(
                            child: Text(
                              'Nenhum serviço encontrado.',
                              style: TextStyle(color: Colors.white54),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            itemCount: filtrados.length,
                            separatorBuilder: (_, _) => const Divider(
                              color: Colors.white12,
                              height: 1,
                            ),
                            itemBuilder: (_, i) {
                              final item = filtrados[i];
                              return ListTile(
                                dense: true,
                                leading: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.indigo.withValues(alpha: 0.35),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    item.codigo,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  item.descricao,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                  ),
                                ),
                                subtitle: Text(
                                  'cTribNac: ${item.cTribNac}',
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                                onTap: () => Navigator.pop(ctx, item),
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    buscaController.dispose();

    if (selecionado != null && mounted) {
      setState(() {
        _codigoServicoController.text = selecionado.codigo;
        _descricaoCodigoSelecionado = selecionado.descricao;
      });
    }
  }

  @override
  void dispose() {
    _codigoServicoController.dispose();
    _descricaoServicoController.dispose();
    _aliquotaIssController.dispose();
    _nomeTomadorController.dispose();
    _cpfCnpjTomadorController.dispose();
    super.dispose();
  }

  double _lerAliquota() {
    final texto = _aliquotaIssController.text.replaceAll(',', '.');
    return double.tryParse(texto) ?? 0.0;
  }

  Future<void> _emitir() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _enviando = true;
      _erro = null;
      _resultado = null;
    });

    try {
      final dataService = Provider.of<DataService>(context, listen: false);
      final empresa = dataService.empresaAtual;

      if (empresa == null) {
        setState(() {
          _enviando = false;
          _erro = 'Empresa não carregada.';
        });
        return;
      }

      final nfseService = NfseService(dataService: dataService, empresa: empresa);

      final nfse = nfseService.montarNfse(
        widget.servico,
        codigoServico: _codigoServicoController.text.trim(),
        descricaoServico: _descricaoServicoController.text.trim(),
        aliquotaIss: _lerAliquota(),
        cpfCnpjTomador: _cpfCnpjTomadorController.text.trim(),
        nomeTomador: _nomeTomadorController.text.trim(),
      );

      await nfseService.salvarRascunho(nfse);
      await _salvarPreferenciasCodigo();

      final resultado = await nfseService.emitir(nfse, issRetido: _issRetido);

      setState(() {
        _enviando = false;
        _resultado = resultado;
        if (!resultado.sucesso) {
          _erro = resultado.mensagem;
        }
      });

      if (resultado.sucesso && mounted) {
        final nfseAutorizada = nfse.copyWith(
          numeroNfse: resultado.numeroNfse,
          chaveAcesso: resultado.chaveAcesso,
          protocolo: resultado.protocolo,
          dataAutorizacao: DateTime.now(),
          status: NfseStatus.autorizado,
          observacao: resultado.mensagem,
          updatedAt: DateTime.now(),
        );
        try {
          await dataService.updateServicoRealizado(
            widget.servico.copyWith(nfse: nfseAutorizada),
          );
        } catch (e) {
          debugPrint('Falha ao vincular a NFS-e ao serviço: $e');
        }

        if (!mounted) return;
        setState(() => _nfseAutorizada = nfseAutorizada);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'NFS-e ${resultado.numeroNfse ?? ''} emitida com sucesso',
            ),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 4),
          ),
        );
      } else if (!resultado.sucesso && mounted) {
        final nfseRejeitada = nfse.copyWith(
          status: NfseStatus.rejeitado,
          observacao: resultado.mensagem,
          updatedAt: DateTime.now(),
        );
        try {
          await dataService.updateServicoRealizado(
            widget.servico.copyWith(nfse: nfseRejeitada),
          );
        } catch (_) {}
      }
    } catch (e) {
      setState(() {
        _enviando = false;
        _erro = 'Erro inesperado: $e';
      });
    }
  }

  /// Abre o DANFSE da nota recém-autorizada (imprimir ou compartilhar).
  Future<void> _abrirDanfse({required bool compartilhar}) async {
    final nfse = _nfseAutorizada;
    if (nfse == null) return;

    final dataService = Provider.of<DataService>(context, listen: false);
    if (compartilhar) {
      await NfsePdfService.compartilhar(
        nfse: nfse,
        servico: widget.servico,
        empresa: dataService.empresaAtual,
      );
    } else {
      await NfsePdfService.imprimir(
        nfse: nfse,
        servico: widget.servico,
        empresa: dataService.empresaAtual,
      );
    }
  }

  InputDecoration _inputDeco({
    required String label,
    String? hint,
    required IconData icon,
    String? suffixText,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      suffixText: suffixText,
      labelStyle: const TextStyle(color: Colors.white70),
      hintStyle: const TextStyle(color: Colors.white54),
      prefixIcon: Icon(icon, color: Colors.white70),
      filled: true,
      fillColor: const Color(0xFF181A1B),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final valorTotal = widget.servico.totalGeral;
    final aliquota = _lerAliquota();
    final issEstimado = valorTotal * (aliquota / 100);
    final credInfo = _statusCredenciais();

    return AppTheme.appBackground(
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Emitir NFS-e'),
          backgroundColor: Colors.transparent,
          elevation: 0,
          foregroundColor: Colors.white,
          actions: [
            if (_resultado != null && _resultado!.sucesso)
              IconButton(
                icon: const Icon(Icons.check_circle, color: Colors.green),
                onPressed: () => Navigator.pop(context, _resultado),
                tooltip: 'Concluir',
              ),
          ],
        ),
        body: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                'Serviço ${widget.servico.numero}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${widget.servico.clienteNome ?? 'Cliente'} • ${_moeda.format(valorTotal)}',
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 20),

              // Tomador
              TextFormField(
                controller: _nomeTomadorController,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco(
                  label: 'Nome do tomador (cliente)',
                  icon: Icons.person,
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Informe o tomador' : null,
              ),
              const SizedBox(height: 12),

              TextFormField(
                controller: _cpfCnpjTomadorController,
                keyboardType: TextInputType.number,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco(
                  label: 'CPF/CNPJ do tomador (opcional para consumidor)',
                  hint: 'Somente números ou formatado',
                  icon: Icons.badge,
                ),
                validator: (v) {
                  final d = (v ?? '').replaceAll(RegExp(r'[^\d]'), '');
                  if (d.isNotEmpty && d.length != 11 && d.length != 14) {
                    return 'CPF deve ter 11 dígitos ou CNPJ 14 dígitos';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),

              // Código do serviço (LC 116 / cTribNac) com seletor pesquisável
              TextFormField(
                controller: _codigoServicoController,
                style: const TextStyle(color: Colors.white),
                onChanged: (_) => setState(_atualizarDescricaoCodigo),
                decoration: _inputDeco(
                  label: 'Código do serviço (LC 116 / cTribNac)',
                  hint: 'Toque na lupa para escolher (ex: 05.08, 14.01)',
                  icon: Icons.category,
                ).copyWith(
                  suffixIcon: TextButton.icon(
                    onPressed: _abrirSeletorCodigoServico,
                    icon: const Icon(Icons.search, size: 18),
                    label: const Text('Selecionar'),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.lightBlueAccent,
                    ),
                  ),
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty)
                        ? 'Informe o código do serviço'
                        : null,
              ),
              if (_descricaoCodigoSelecionado != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 4, right: 4),
                  child: Text(
                    _descricaoCodigoSelecionado!,
                    style: const TextStyle(
                      color: Colors.lightBlueAccent,
                      fontSize: 12,
                    ),
                  ),
                ),
              const SizedBox(height: 12),

              // Descrição
              TextFormField(
                controller: _descricaoServicoController,
                maxLines: 3,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco(
                  label: 'Descrição do serviço',
                  icon: Icons.description,
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Informe a descrição' : null,
              ),
              const SizedBox(height: 12),

              // Alíquota ISS
              TextFormField(
                controller: _aliquotaIssController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                style: const TextStyle(color: Colors.white),
                onChanged: (_) => setState(() {}),
                decoration: _inputDeco(
                  label: 'Alíquota ISS (%)',
                  hint: 'Ex: 5,00',
                  icon: Icons.percent,
                  suffixText: '%',
                ),
                validator: (v) {
                  if (v == null || v.isEmpty) return 'Informe a alíquota';
                  if (double.tryParse(v.replaceAll(',', '.')) == null) {
                    return 'Alíquota inválida';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 8),

              SwitchListTile(
                value: _issRetido,
                onChanged: (v) => setState(() => _issRetido = v),
                title: const Text(
                  'ISS retido pelo tomador',
                  style: TextStyle(color: Colors.white, fontSize: 14),
                ),
                subtitle: const Text(
                  'Marque apenas se o cliente for responsável pelo recolhimento do ISS',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                contentPadding: EdgeInsets.zero,
              ),
              const SizedBox(height: 12),

              // Resumo dos valores
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                ),
                child: Column(
                  children: [
                    _linhaResumo('Valor dos serviços', _moeda.format(valorTotal)),
                    _linhaResumo(
                      'ISS (${aliquota.toStringAsFixed(2)}%)',
                      _moeda.format(issEstimado),
                    ),
                    const Divider(color: Colors.white24, height: 24),
                    _linhaResumo(
                      'Total da NFS-e',
                      _moeda.format(valorTotal),
                      negrito: true,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              _aviso(credInfo.$2, tipo: credInfo.$1 ? 'info' : 'alerta'),

              const SizedBox(height: 20),

              if (_erro != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.redAccent.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    _erro!,
                    style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                  ),
                ),

              if (_resultado != null && _resultado!.sucesso) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.greenAccent.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Column(
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.check_circle, color: Colors.greenAccent),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'NFS-e autorizada!',
                              style: TextStyle(
                                color: Colors.greenAccent,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_resultado!.numeroNfse != null)
                        Text(
                          'Número: ${_resultado!.numeroNfse}',
                          style: const TextStyle(color: Colors.white70),
                        ),
                      if (_resultado!.chaveAcesso != null)
                        Text(
                          'Chave: ${_resultado!.chaveAcesso}',
                          style: const TextStyle(color: Colors.white70),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                if (_nfseAutorizada != null)
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _abrirDanfse(compartilhar: false),
                          icon: const Icon(Icons.print, size: 18),
                          label: const Text('Ver DANFSE'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white38),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _abrirDanfse(compartilhar: true),
                          icon: const Icon(Icons.share, size: 18),
                          label: const Text('Enviar'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white38),
                          ),
                        ),
                      ),
                    ],
                  ),
              ],

              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: _enviando ? null : _emitir,
                  icon: _enviando
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation(Colors.white),
                          ),
                        )
                      : const Icon(Icons.send, size: 20),
                  label: Text(
                    _enviando ? 'Enviando...' : 'Emitir NFS-e',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green.shade700,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _linhaResumo(String label, String valor, {bool negrito = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              color: Colors.white70,
              fontSize: 13,
              fontWeight: negrito ? FontWeight.bold : FontWeight.normal,
            ),
          ),
          Text(
            valor,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  (bool, String) _statusCredenciais() {
    try {
      final dataService = Provider.of<DataService>(context, listen: false);
      final empresa = dataService.empresaAtual;
      if (empresa == null) {
        return (false, 'Empresa não carregada.');
      }
      final nfseService = NfseService(dataService: dataService, empresa: empresa);
      final amb =
          (empresa.ambienteHomologacao ?? true) ? 'Homologação' : 'Produção';
      final cnpjOk =
          (empresa.cnpj?.replaceAll(RegExp(r'[^\d]'), '').length ?? 0) == 14;
      final ibgeOk =
          (empresa.codigoIBGE?.replaceAll(RegExp(r'[^\d]'), '').length ?? 0) ==
              7;

      if (!cnpjOk) {
        return (false, 'CNPJ da empresa não cadastrado (Cadastro de Empresa).');
      }
      if (nfseService.temCertificadoA1) {
        if (!ibgeOk) {
          return (
            false,
            'Código IBGE do município (7 dígitos) não configurado na empresa.',
          );
        }
        return (
          true,
          'Emissão via Certificado A1 (Bridge Local -> NFS-e Nacional, ambiente $amb).',
        );
      }
      if (nfseService.temFocusNFe) {
        return (true, 'Emissão via Focus NFe API v2 (ambiente $amb).');
      }
      return (
        false,
        'Configure o Certificado Digital A1 (ou Token Focus NFe) em Cadastro de Empresa para emitir.',
      );
    } catch (_) {
      return (false, 'Não foi possível verificar as credenciais da empresa.');
    }
  }

  Widget _aviso(String texto, {required String tipo}) {
    final cor = tipo == 'alerta' ? Colors.orange : Colors.blue;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cor.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            tipo == 'alerta' ? Icons.warning : Icons.info,
            color: cor,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(texto, style: TextStyle(color: cor, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
