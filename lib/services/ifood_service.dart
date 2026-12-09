import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sistema_exodo_novo/models/ifood_pedido.dart';

/// Erro retornado pelo backend do iFood ou pela comunicação HTTP.
class IfoodApiException implements Exception {
  final String mensagem;
  final int? statusCode;
  final String? detalhe;

  const IfoodApiException(this.mensagem, {this.statusCode, this.detalhe});

  @override
  String toString() {
    if (detalhe == null || detalhe!.trim().isEmpty) return mensagem;
    return '$mensagem: ${detalhe!.trim()}';
  }
}

/// Configuração do backend iFood para uma empresa.
class IfoodConfig {
  /// URL do backend, ex.: `http://127.0.0.1:8107`.
  final String baseUrl;

  /// Chave enviada no header `x-api-key`.
  final String apiKey;

  /// Opcional: `empresa_id` da integração no backend. Vazio consulta todas.
  final String empresaId;

  const IfoodConfig({
    this.baseUrl = '',
    this.apiKey = '',
    this.empresaId = '',
  });

  bool get configurado => baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  /// Raiz do backend, sem barra final e sem o sufixo `/api/ifood`.
  String get urlRaiz {
    var url = baseUrl.trim();
    if (url.isEmpty) return '';
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'http://$url';
    }
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    final sufixo = '/api/ifood';
    if (url.toLowerCase().endsWith(sufixo)) {
      url = url.substring(0, url.length - sufixo.length);
    }
    return url;
  }

  String get urlApi => '$urlRaiz/api/ifood';

  IfoodConfig copyWith({String? baseUrl, String? apiKey, String? empresaId}) {
    return IfoodConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      empresaId: empresaId ?? this.empresaId,
    );
  }
}

/// Cliente do backend dedicado do iFood.
///
/// O app nunca fala com o iFood diretamente: toda a integração (token,
/// polling, ack e payload) fica no backend e é acessada com `x-api-key`.
class IfoodService {
  final IfoodConfig config;

  IfoodService({required this.config});

  static const String _chaveBase = 'ifood.base_url';
  static const String _chaveApiKey = 'ifood.api_key';
  static const String _chaveEmpresa = 'ifood.empresa_id';

  /// Carrega a configuração salva para a empresa local.
  static Future<IfoodConfig> carregarConfig(String empresaId) async {
    final prefs = await SharedPreferences.getInstance();
    final sufixo = empresaId.trim().isEmpty ? 'default' : empresaId.trim();
    return IfoodConfig(
      baseUrl: prefs.getString('$_chaveBase.$sufixo') ?? '',
      apiKey: prefs.getString('$_chaveApiKey.$sufixo') ?? '',
      empresaId: prefs.getString('$_chaveEmpresa.$sufixo') ?? '',
    );
  }

  /// Salva a configuração do backend para a empresa local.
  static Future<void> salvarConfig(
    String empresaId,
    IfoodConfig config,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final sufixo = empresaId.trim().isEmpty ? 'default' : empresaId.trim();
    await prefs.setString('$_chaveBase.$sufixo', config.baseUrl.trim());
    await prefs.setString('$_chaveApiKey.$sufixo', config.apiKey.trim());
    await prefs.setString('$_chaveEmpresa.$sufixo', config.empresaId.trim());
  }

  /// Remove a configuração local (não mexe no backend).
  static Future<void> limparConfig(String empresaId) async {
    final prefs = await SharedPreferences.getInstance();
    final sufixo = empresaId.trim().isEmpty ? 'default' : empresaId.trim();
    await prefs.remove('$_chaveBase.$sufixo');
    await prefs.remove('$_chaveApiKey.$sufixo');
    await prefs.remove('$_chaveEmpresa.$sufixo');
  }

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    'x-api-key': config.apiKey,
  };

  Uri _uri(String caminho, [Map<String, String>? query]) {
    final uri = Uri.parse('${config.urlApi}$caminho');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> _enviar(
    String metodo,
    Uri uri, {
    Map<String, dynamic>? corpo,
    bool autenticado = true,
  }) async {
    http.Response resposta;
    try {
      final headers = autenticado ? _headers : const {'Accept': 'application/json'};
      if (metodo == 'GET') {
        resposta = await http
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 20));
      } else {
        resposta = await http
            .post(
              uri,
              headers: headers,
              body: corpo == null ? null : jsonEncode(corpo),
            )
            .timeout(const Duration(seconds: 30));
      }
    } on TimeoutException {
      throw const IfoodApiException(
        'O backend do iFood demorou para responder. Confira se ele está rodando.',
      );
    } catch (erro) {
      throw IfoodApiException(
        'Não foi possível falar com o backend do iFood. '
        'Confira a URL e se o serviço está online.',
        detalhe: erro.toString(),
      );
    }

    final texto = utf8.decode(resposta.bodyBytes, allowMalformed: true);
    dynamic decodificado;
    if (texto.trim().isNotEmpty) {
      try {
        decodificado = jsonDecode(texto);
      } catch (_) {
        decodificado = null;
      }
    }

    if (resposta.statusCode < 200 || resposta.statusCode >= 300) {
      final detalhe = decodificado is Map
          ? (decodificado['detail'] ?? decodificado['erro'] ?? texto).toString()
          : (decodificado?.toString() ?? texto);
      final mensagem = switch (resposta.statusCode) {
        401 => 'Chave da API recusada pelo backend',
        403 => 'Acesso negado pelo backend',
        404 => 'Endpoint não encontrado no backend',
        422 => 'Dados inválidos enviados ao backend',
        >= 500 => 'Erro interno no backend do iFood',
        _ => 'O backend recusou a requisição (${resposta.statusCode})',
      };
      throw IfoodApiException(
        mensagem,
        statusCode: resposta.statusCode,
        detalhe: detalhe,
      );
    }

    if (decodificado is Map<String, dynamic>) return decodificado;
    if (decodificado is Map) return Map<String, dynamic>.from(decodificado);
    if (decodificado == null) return <String, dynamic>{};
    throw IfoodApiException(
      'Resposta inesperada do backend do iFood.',
      detalhe: texto,
    );
  }

  /// Verifica se o backend está online (endpoint público `/health`).
  Future<IfoodHealth> health() async {
    final dados = await _enviar(
      'GET',
      Uri.parse('${config.urlRaiz}/health'),
      autenticado: false,
    );
    return IfoodHealth.fromMap(dados);
  }

  /// Estado do polling e das integrações cadastradas.
  Future<IfoodStatus> status() async {
    final dados = await _enviar('GET', _uri('/status'));
    return IfoodStatus.fromMap(dados);
  }

  /// Lista os pedidos recebidos pelo backend.
  Future<List<IfoodPedido>> listarPedidos({
    String? empresaId,
    String? situacao,
    int limite = 100,
  }) async {
    final filtroEmpresa = (empresaId ?? config.empresaId).trim();
    final filtroSituacao = (situacao ?? '').trim().toLowerCase();
    final dados = await _enviar(
      'GET',
      _uri('/pedidos', {
        if (filtroEmpresa.isNotEmpty) 'empresa_id': filtroEmpresa,
        if (filtroSituacao.isNotEmpty && filtroSituacao != 'todos')
          'situacao': filtroSituacao,
        'limite': limite.toString(),
      }),
    );
    final lista = dados['pedidos'];
    if (lista is! List) return const [];
    return lista
        .whereType<Map>()
        .map((item) => IfoodPedido.fromMap(Map<String, dynamic>.from(item)))
        .toList();
  }

  /// Busca um pedido específico.
  Future<IfoodPedido?> obterPedido(String orderId) async {
    try {
      final dados = await _enviar(
        'GET',
        _uri('/pedidos/${Uri.encodeComponent(orderId)}'),
      );
      final pedido = dados['pedido'];
      if (pedido is Map) {
        return IfoodPedido.fromMap(Map<String, dynamic>.from(pedido));
      }
      return null;
    } on IfoodApiException catch (erro) {
      if (erro.statusCode == 404) return null;
      rethrow;
    }
  }

  /// Força uma rodada de polling no backend.
  Future<Map<String, dynamic>> sincronizar({String? empresaId}) async {
    final filtroEmpresa = (empresaId ?? config.empresaId).trim();
    return _enviar(
      'POST',
      _uri('/sincronizar'),
      corpo: {
        if (filtroEmpresa.isNotEmpty) 'empresa_id': filtroEmpresa,
      },
    );
  }

  Future<IfoodPedido> _acao(String orderId, String acao) async {
    final dados = await _enviar(
      'POST',
      _uri('/pedidos/${Uri.encodeComponent(orderId)}/$acao'),
    );
    final pedido = dados['pedido'];
    if (pedido is Map) {
      return IfoodPedido.fromMap(Map<String, dynamic>.from(pedido));
    }
    throw const IfoodApiException(
      'O backend respondeu sem o pedido atualizado.',
    );
  }

  Future<IfoodPedido> confirmar(String orderId) => _acao(orderId, 'confirmar');

  Future<IfoodPedido> marcarPronto(String orderId) => _acao(orderId, 'pronto');

  Future<IfoodPedido> despachar(String orderId) => _acao(orderId, 'despachar');

  Future<IfoodPedido> cancelar(
    String orderId, {
    String motivo = 'Cancelado pelo Sistema Êxodo',
    String? cancelCodeId,
  }) async {
    final dados = await _enviar(
      'POST',
      _uri('/pedidos/${Uri.encodeComponent(orderId)}/cancelar'),
      corpo: {
        'motivo': motivo,
        if (cancelCodeId != null && cancelCodeId.trim().isNotEmpty)
          'cancel_code_id': cancelCodeId.trim(),
      },
    );
    final pedido = dados['pedido'];
    if (pedido is Map) {
      return IfoodPedido.fromMap(Map<String, dynamic>.from(pedido));
    }
    throw const IfoodApiException(
      'O backend respondeu sem o pedido atualizado.',
    );
  }

  /// Marca/desmarca um pedido como já importado no Sistema Êxodo.
  Future<void> marcarImportado(
    String orderId, {
    bool importado = true,
  }) async {
    await _enviar(
      'POST',
      _uri('/pedidos/${Uri.encodeComponent(orderId)}/importado'),
      corpo: {'importado': importado},
    );
  }

  /// Motivos de cancelamento aceitos pelo iFood para o pedido.
  Future<List<Map<String, dynamic>>> motivosCancelamento(
    String orderId,
  ) async {
    final dados = await _enviar(
      'GET',
      _uri('/pedidos/${Uri.encodeComponent(orderId)}/motivos-cancelamento'),
    );
    final lista = dados['motivos'];
    if (lista is! List) return const [];
    return lista
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }
}
