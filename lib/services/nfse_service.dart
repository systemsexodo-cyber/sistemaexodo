import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/cliente.dart';
import '../models/empresa.dart';
import '../models/nfse.dart';
import '../models/servico_realizado.dart';
import '../services/data_service.dart';
import '../services/local_bridge_detector.dart';

/// Resultado da tentativa de emissão, consulta ou cancelamento da NFS-e.
class NfseEmitResult {
  final bool sucesso;
  final String? numeroNfse;
  final String? chaveAcesso;
  final String? protocolo;
  final String? mensagem;
  final dynamic respostaBruta;

  NfseEmitResult({
    required this.sucesso,
    this.numeroNfse,
    this.chaveAcesso,
    this.protocolo,
    this.mensagem,
    this.respostaBruta,
  });
}

/// Serviço de emissão de Nota Fiscal de Serviço Eletrônica (NFS-e).
///
/// Suporta dois modos de emissão dentro do próprio sistema:
/// 1. **Certificado Digital A1 via Bridge Local** (`backend_nfce` / SEFIN Nacional):
///    monta e assina o XML da DPS e transmite em mTLS para a NFS-e Nacional.
/// 2. **Focus NFe API v2** (fallback quando a empresa possui [Empresa.focusNFeToken]
///    e não usa Certificado A1 no bridge).
class NfseService {
  final DataService dataService;
  final Empresa empresa;

  NfseService({required this.dataService, required this.empresa});

  String get _cnpjDigits =>
      empresa.cnpj?.replaceAll(RegExp(r'[^\d]'), '') ?? '';

  String get _imDigits =>
      empresa.inscricaoMunicipal?.replaceAll(RegExp(r'[^\d]'), '') ?? '';

  String get _codigoMunicipio =>
      empresa.codigoIBGE?.replaceAll(RegExp(r'[^\d]'), '') ?? '';

  bool get _homologacao => empresa.ambienteHomologacao ?? true;

  String? get _certificadoBase64 {
    final bytes = empresa.configuracoes?['certificadoDigitalBytes'] ??
        empresa.configuracoes?['certificado_base64'];
    if (bytes != null && bytes.toString().trim().isNotEmpty) {
      return bytes.toString().trim();
    }
    final url = empresa.certificadoDigitalUrl?.trim() ?? '';
    if (url.isNotEmpty) {
      return url;
    }
    return null;
  }

  String get _senhaCertificado =>
      empresa.senhaCertificado ??
      empresa.configuracoes?['certificadoDigitalSenha']?.toString() ??
      empresa.configuracoes?['senha_certificado']?.toString() ??
      '';

  bool get temCertificadoA1 => (_certificadoBase64 ?? '').isNotEmpty;

  bool get temFocusNFe => (empresa.focusNFeToken ?? '').trim().isNotEmpty;

  bool get temCredenciais => temCertificadoA1 || temFocusNFe;

  /// Busca o cliente cadastrado pelo `clienteId` do serviço (para obter CPF/CNPJ real).
  Cliente? buscarClienteDoServico(ServicoRealizado servico) {
    final cid = servico.clienteId;
    if (cid == null || cid.isEmpty) return null;
    for (final c in dataService.clientes) {
      if (c.id == cid) return c;
    }
    return null;
  }

  /// Constrói um [Nfse] (rascunho) a partir de um [ServicoRealizado].
  Nfse montarNfse(
    ServicoRealizado servico, {
    required String codigoServico,
    required String descricaoServico,
    required double aliquotaIss,
    String? cpfCnpjTomador,
    String? nomeTomador,
  }) {
    final cliente = buscarClienteDoServico(servico);
    final docBruto = cpfCnpjTomador ?? cliente?.cpfCnpj ?? '';
    final tomadorDoc = docBruto.replaceAll(RegExp(r'[^\d]'), '');
    final tomadorNome = (nomeTomador?.trim().isNotEmpty ?? false)
        ? nomeTomador!.trim()
        : (servico.clienteNome?.trim().isNotEmpty ?? false)
            ? servico.clienteNome!.trim()
            : (cliente?.nome ?? 'Consumidor final');

    final existente = servico.nfse;
    final valorServicos = servico.totalGeral;
    final valorIss = valorServicos * (aliquotaIss / 100);

    return Nfse(
      id: existente?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
      servicoId: servico.id,
      numeroServico: servico.numero,
      numeroNfse: existente?.numeroNfse,
      serie: existente?.serie ?? '1',
      chaveAcesso: existente?.chaveAcesso,
      protocolo: existente?.protocolo,
      dataEmissao: DateTime.now(),
      valorServicos: valorServicos,
      aliquotaIss: aliquotaIss,
      valorIss: valorIss,
      valorTotal: valorServicos,
      codigoServico: codigoServico,
      descricaoServico: descricaoServico,
      cpfCnpjTomador: tomadorDoc,
      nomeTomador: tomadorNome,
      status: NfseStatus.rascunho,
      createdAt: existente?.createdAt ?? DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Salva o estado da NFS-e vinculada ao serviço no banco local e nuvem.
  Future<void> salvarRascunho(Nfse nfse) async {
    ServicoRealizado? servico;
    for (final s in dataService.servicosRealizados) {
      if (s.id == nfse.servicoId) {
        servico = s;
        break;
      }
    }
    if (servico == null) {
      debugPrint(
        '>>> [NFS-e] Serviço ${nfse.servicoId} não encontrado - nota não persistida.',
      );
      return;
    }

    await dataService.updateServicoRealizado(servico.copyWith(nfse: nfse));
    debugPrint(
      '>>> [NFS-e] Nota salva em ${servico.numero}: '
      '${nfse.status.name} - R\$ ${nfse.valorTotal.toStringAsFixed(2)}',
    );
  }

  /// Emite a NFS-e usando o Bridge Local (Certificado A1 -> SEFIN Nacional)
  /// ou Focus NFe API v2 (se configurado apenas token Focus NFe).
  Future<NfseEmitResult> emitir(Nfse nfse, {bool issRetido = false}) async {
    if (_cnpjDigits.length != 14) {
      return NfseEmitResult(
        sucesso: false,
        mensagem: 'CNPJ da empresa inválido ou não cadastrado.',
      );
    }

    if (!temCredenciais) {
      return NfseEmitResult(
        sucesso: false,
        mensagem:
            'Nenhum Certificado Digital A1 ou Token Focus NFe configurado na empresa. '
            'Configure em Cadastro de Empresa antes de emitir.',
      );
    }

    if (temCertificadoA1) {
      return _emitirViaBridge(nfse, issRetido: issRetido);
    }
    return _emitirViaFocusNFe(nfse, issRetido: issRetido);
  }

  Map<String, dynamic> _empresaBridgePayload() => {
        'cnpj': _cnpjDigits,
        'inscricao_municipal': _imDigits,
        'codigo_municipio': _codigoMunicipio,
        'razao_social': empresa.razaoSocial,
        'nome_fantasia': empresa.nomeFantasia,
        'crt': (empresa.crt ?? 1).toString(),
        'ambiente': _homologacao ? 2 : 1,
        'certificado_base64': _certificadoBase64 ?? '',
        'senha_certificado': _senhaCertificado,
      };

  Future<NfseEmitResult> _emitirViaBridge(
    Nfse nfse, {
    bool issRetido = false,
  }) async {
    if (_codigoMunicipio.length != 7) {
      return NfseEmitResult(
        sucesso: false,
        mensagem:
            'Código IBGE do município da empresa deve ter 7 dígitos (Cadastro de Empresa).',
      );
    }

    final bridgeUrl = await LocalBridgeDetector.getBridgeUrl();
    final numeroDps =
        int.tryParse(nfse.numeroServico.replaceAll(RegExp(r'[^\d]'), '')) ??
            (DateTime.now().millisecondsSinceEpoch % 999999999);

    final payload = {
      'empresa': _empresaBridgePayload(),
      'tomador': {
        'cpf_cnpj': nfse.cpfCnpjTomador,
        'nome': nfse.nomeTomador,
      },
      'servico': {
        'codigo': nfse.codigoServico,
        'descricao': nfse.descricaoServico,
        'valor_servicos': nfse.valorServicos,
        'aliquota_iss': nfse.aliquotaIss,
        'iss_retido': issRetido,
      },
      'serie': nfse.serie ?? '1',
      'numero_dps': numeroDps > 0 ? numeroDps : 1,
      'ambiente': _homologacao ? 2 : 1,
    };

    debugPrint('>>> [NFS-e] Enviando DPS para Bridge: $bridgeUrl/api/nfse/emitir');

    try {
      final resposta = await http
          .post(
            Uri.parse('$bridgeUrl/api/nfse/emitir'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 60));

      Map<String, dynamic> dados;
      try {
        dados = jsonDecode(resposta.body) as Map<String, dynamic>;
      } catch (_) {
        return NfseEmitResult(
          sucesso: false,
          mensagem:
              'Resposta inválida do Bridge (HTTP ${resposta.statusCode}): ${resposta.body}',
        );
      }
      final sucesso = dados['sucesso'] == true;
      String? msg = dados['mensagem']?.toString() ??
          dados['detail']?.toString() ??
          dados['error']?.toString();
      if (!sucesso && resposta.statusCode == 404) {
        msg =
            'O Bridge em execução na porta 8000 é uma versão antiga sem NFS-e (HTTP 404). '
            'Feche o ExodoNfceBridge na bandeja do Windows ou execute o instalador Setup_Sistema_Exodo da mesma versão do sistema.';
      }

      return NfseEmitResult(
        sucesso: sucesso,
        numeroNfse: dados['numero_nfse']?.toString(),
        chaveAcesso: dados['chave_acesso']?.toString(),
        protocolo: dados['protocolo']?.toString(),
        mensagem: msg ??
            (sucesso
                ? 'NFS-e autorizada.'
                : 'Erro HTTP ${resposta.statusCode} ao emitir NFS-e.'),
        respostaBruta: dados,
      );
    } catch (e) {
      return NfseEmitResult(
        sucesso: false,
        mensagem:
            'Não foi possível conectar ao Bridge Local ($bridgeUrl). '
            'Verifique se o Emissor NFC-e/NFS-e está aberto. Detalhes: $e',
      );
    }
  }

  String get _focusBaseUrl => _homologacao
      ? 'https://homologacao.focusnfe.com.br/v2'
      : 'https://api.focusnfe.com.br/v2';

  Map<String, String> get _focusHeaders {
    final token = (empresa.focusNFeToken ?? '').trim();
    final basic = base64Encode(utf8.encode('$token:'));
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Authorization': 'Basic $basic',
    };
  }

  Future<NfseEmitResult> _emitirViaFocusNFe(
    Nfse nfse, {
    bool issRetido = false,
  }) async {
    final ref = nfse.id;
    final doc = nfse.cpfCnpjTomador.replaceAll(RegExp(r'[^\d]'), '');
    final payload = {
      'data_emissao': DateTime.now().toIso8601String(),
      'prestador': {
        'cnpj': _cnpjDigits,
        if (_imDigits.isNotEmpty) 'inscricao_municipal': _imDigits,
        if (_codigoMunicipio.isNotEmpty) 'codigo_municipio': _codigoMunicipio,
      },
      'tomador': {
        if (doc.length == 11) 'cpf': doc,
        if (doc.length == 14) 'cnpj': doc,
        'razao_social': nfse.nomeTomador,
      },
      'servico': {
        'aliquota': nfse.aliquotaIss,
        'discriminacao': nfse.descricaoServico,
        'iss_retido': issRetido,
        'item_lista_servico': nfse.codigoServico,
        'valor_servicos': nfse.valorServicos,
      },
    };

    try {
      final resposta = await http
          .post(
            Uri.parse('$_focusBaseUrl/nfse?ref=$ref'),
            headers: _focusHeaders,
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 60));

      final dados = jsonDecode(resposta.body) as Map<String, dynamic>;
      if (resposta.statusCode >= 200 && resposta.statusCode < 300) {
        final status = dados['status']?.toString() ?? '';
        final erro = status == 'erro_autorizacao';
        return NfseEmitResult(
          sucesso: !erro,
          numeroNfse: dados['numero']?.toString(),
          chaveAcesso: dados['codigo_verificacao']?.toString() ?? ref,
          protocolo: dados['ref']?.toString() ?? ref,
          mensagem: erro
              ? (dados['erros']?.toString() ?? 'Erro de autorização Focus NFe.')
              : 'NFS-e enviada para processamento (${status.isEmpty ? 'OK' : status}).',
          respostaBruta: dados,
        );
      }

      return NfseEmitResult(
        sucesso: false,
        mensagem:
            dados['mensagem']?.toString() ?? 'Erro ${resposta.statusCode} Focus NFe.',
        respostaBruta: dados,
      );
    } catch (e) {
      return NfseEmitResult(
        sucesso: false,
        mensagem: 'Erro ao conectar com Focus NFe: $e',
      );
    }
  }

  /// Cancela uma NFS-e já autorizada.
  Future<NfseEmitResult> cancelar(Nfse nfse, {String motivo = ''}) async {
    final chave = nfse.chaveAcesso ?? '';
    final numero = nfse.numeroNfse ?? '';
    if (chave.isEmpty && numero.isEmpty) {
      return NfseEmitResult(
        sucesso: false,
        mensagem: 'NFS-e sem número/chave para cancelar.',
      );
    }

    if (!temCredenciais) {
      return NfseEmitResult(
        sucesso: false,
        mensagem: 'Certificado A1 ou Token Focus NFe não configurado na empresa.',
      );
    }

    final motivoFinal = motivo.trim().isEmpty
        ? 'Cancelamento solicitado pelo emitente'
        : motivo.trim();

    if (temCertificadoA1) {
      final bridgeUrl = await LocalBridgeDetector.getBridgeUrl();
      try {
        final resposta = await http
            .post(
              Uri.parse('$bridgeUrl/api/nfse/cancelar'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'empresa': _empresaBridgePayload(),
                'chave_acesso': chave,
                'numero_nfse': numero,
                'motivo': motivoFinal,
                'ambiente': _homologacao ? 2 : 1,
              }),
            )
            .timeout(const Duration(seconds: 60));

        final dados = jsonDecode(resposta.body) as Map<String, dynamic>;
        return NfseEmitResult(
          sucesso: dados['sucesso'] == true,
          protocolo: dados['protocolo']?.toString(),
          mensagem: dados['mensagem']?.toString() ?? 'Cancelamento processado.',
          respostaBruta: dados,
        );
      } catch (e) {
        return NfseEmitResult(
          sucesso: false,
          mensagem: 'Erro ao cancelar via Bridge Local: $e',
        );
      }
    }

    // Focus NFe v2
    try {
      final ref = nfse.protocolo ?? nfse.id;
      final resposta = await http
          .delete(
            Uri.parse('$_focusBaseUrl/nfse/$ref'),
            headers: _focusHeaders,
            body: jsonEncode({'justificativa': motivoFinal}),
          )
          .timeout(const Duration(seconds: 60));
      final dados = jsonDecode(resposta.body);
      final ok = resposta.statusCode >= 200 && resposta.statusCode < 300;
      return NfseEmitResult(
        sucesso: ok,
        mensagem: ok ? 'NFS-e cancelada.' : 'Erro ${resposta.statusCode} ao cancelar.',
        respostaBruta: dados,
      );
    } catch (e) {
      return NfseEmitResult(
        sucesso: false,
        mensagem: 'Erro ao cancelar na Focus NFe: $e',
      );
    }
  }

  /// Consulta o status de uma NFS-e já emitida.
  Future<Map<String, dynamic>?> consultar(Nfse nfse) async {
    final chave = nfse.chaveAcesso ?? '';
    if (temCertificadoA1 && chave.isNotEmpty) {
      try {
        final bridgeUrl = await LocalBridgeDetector.getBridgeUrl();
        final resposta = await http
            .post(
              Uri.parse('$bridgeUrl/api/nfse/consultar'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'empresa': _empresaBridgePayload(),
                'chave_acesso': chave,
                'ambiente': _homologacao ? 2 : 1,
              }),
            )
            .timeout(const Duration(seconds: 30));
        if (resposta.statusCode >= 200 && resposta.statusCode < 300) {
          return jsonDecode(resposta.body) as Map<String, dynamic>;
        }
      } catch (e) {
        debugPrint('>>> [NFS-e] Erro ao consultar via Bridge: $e');
      }
      return null;
    }

    if (temFocusNFe) {
      try {
        final ref = nfse.protocolo ?? nfse.id;
        final resposta = await http
            .get(
              Uri.parse('$_focusBaseUrl/nfse/$ref'),
              headers: _focusHeaders,
            )
            .timeout(const Duration(seconds: 30));
        if (resposta.statusCode >= 200 && resposta.statusCode < 300) {
          return jsonDecode(resposta.body) as Map<String, dynamic>;
        }
      } catch (e) {
        debugPrint('>>> [NFS-e] Erro ao consultar na Focus NFe: $e');
      }
    }
    return null;
  }
}
