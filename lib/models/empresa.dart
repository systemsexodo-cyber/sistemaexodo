import 'package:sistema_exodo_novo/models/adicional_produto.dart';
import 'package:sistema_exodo_novo/models/forma_pagamento_custom.dart';

/// Modelo para representar uma empresa
class Empresa {
  final String id;
  final String razaoSocial;
  final String? nomeFantasia;
  final String? cnpj;
  final String? inscricaoEstadual;
  final String? inscricaoMunicipal;
  final int?
  crt; // Código de Regime Tributário (CRT): 1=Simples Nacional, 2=Simples Nacional - Excesso de Sublimite, 3=Regime Normal
  final String slug; // Link personalizado (friendly URL)

  // Contato
  final String? email;
  final String? telefone;
  final String? celular;
  final String? site;

  // Endereço
  final String? endereco;
  final String? numero;
  final String? complemento;
  final String? bairro;
  final String? cidade;
  final String? estado;
  final String? cep;
  final String? codigoIBGE; // Código IBGE do município (7 dígitos)

  // Configurações
  final String? logoUrl;
  final String? corPrimaria; // Cor principal da empresa (hex)
  final String? corSecundaria; // Cor secundária da empresa (hex)
  final bool ativo;
  final DateTime createdAt;
  final DateTime updatedAt;

  // Configurações NFC-e
  final String?
  certificadoDigitalUrl; // URL ou path do certificado digital (.pfx)
  final String? senhaCertificado; // Senha do certificado digital
  final String?
  csc; // Código de Segurança do Contribuinte (fornecido pela SEFAZ)
  final String? cscIdToken; // ID Token do CSC (fornecido pela SEFAZ)
  final String? serieNFCe; // Série da NFC-e (padrão: "1")
  final bool?
  ambienteHomologacao; // true = Homologação, false = Produção (padrão: true)
  final String?
  focusNFeToken; // Token da API Focus NFe (para emissão sem backend)

  // Configurações do sistema
  final Map<String, dynamic>?
  configuracoes; // Configurações específicas da empresa
  final List<String>
  perfisDePreco; // Perfis de preço de clientes (ex: Revenda, VIP)

  // Controle de acesso às telas
  final Set<String>?
  telasPermitidas; // Códigos das telas que podem ser acessadas (null = todas permitidas)

  // Configurações WhatsApp (Evolution API)
  final String?
  whatsappApiUrl; // URL da Evolution API (ex: https://xxx.up.railway.app)
  final String? whatsappApiKey; // API Key da Evolution API
  final String?
  whatsappInstanceName; // Nome da instância (ex: empresa_principal)
  final String? whatsappTipo; // 'evolution' ou 'twilio'
  final bool whatsappAtivo; // Se as notificações WhatsApp estão ativas
  final bool moduloPet; // Se o módulo Pet Shop está ativo
  final List<AdicionalProduto>
  modelosAdicionais; // Modelos de adicionais reutilizáveis

  // Fiscal / Contabilidade
  final String?
  emailContabilidade; // E-mail da contabilidade para envio de XMLs
  final bool
  envioFiscalAutomatico; // Se deve enviar no dia 01 de cada mês automaticamente
  final bool
  incluirTaxaEntregaNfce; // Incluir taxa de entrega no valor total da NFC-e
  final bool
  incluirServicoGarcomNfce; // Incluir serviço do garçom (10%) no valor total da NFC-e

  Empresa({
    required this.id,
    required this.razaoSocial,
    required this.slug,
    this.nomeFantasia,
    this.cnpj,
    this.inscricaoEstadual,
    this.inscricaoMunicipal,
    this.crt,
    this.email,
    this.telefone,
    this.celular,
    this.site,
    this.endereco,
    this.numero,
    this.complemento,
    this.bairro,
    this.cidade,
    this.estado,
    this.cep,
    this.codigoIBGE,
    this.logoUrl,
    this.corPrimaria,
    this.corSecundaria,
    this.ativo = true,
    required this.createdAt,
    required this.updatedAt,
    this.certificadoDigitalUrl,
    this.senhaCertificado,
    this.csc,
    this.cscIdToken,
    this.serieNFCe,
    this.ambienteHomologacao,
    this.focusNFeToken,
    this.configuracoes,
    this.perfisDePreco = const [],
    this.telasPermitidas,
    this.whatsappApiUrl,
    this.whatsappApiKey,
    this.whatsappInstanceName,
    this.whatsappTipo = 'evolution',
    this.whatsappAtivo = false,
    this.moduloPet = false,
    this.modelosAdicionais = const [],
    this.emailContabilidade,
    this.envioFiscalAutomatico = false,
    this.incluirTaxaEntregaNfce = true,
    this.incluirServicoGarcomNfce = true,
  });

  /// Retorna o nome de exibição (nome fantasia ou razão social)
  String get nomeExibicao => nomeFantasia ?? razaoSocial;

  /// Número (com DDD) que recebe o resumo do dia pelo WhatsApp.
  ///
  /// Fica em `configuracoes['whatsapp_numero_resumo']` porque essa coluna JSONB
  /// já sincroniza entre banco local e nuvem — não precisa de migração de schema.  /// É o ÚNICO destino aceito pelo resumo: sem ele, nada é enviado.
  String? get whatsappNumeroResumo {
    final raw = configuracoes?['whatsapp_numero_resumo'];
    final numero = raw?.toString().trim() ?? '';
    return numero.isEmpty ? null : numero;
  }
  /// Prazo padrão (em dias) da validade dos orçamentos.
  /// `0` significa orçamento sem validade.
  static const int orcamentoValidadeDiasPadrao = 30;

  /// Prazo (em dias) da validade dos orçamentos configurado para a empresa.
  ///
  /// Fica em `configuracoes['orcamento_validade_dias']` porque essa coluna
  /// JSONB já sincroniza entre banco local e nuvem — não precisa de migração.
  int get orcamentoValidadeDias {
    final raw = configuracoes?['orcamento_validade_dias'];
    if (raw is int) return raw;
    return int.tryParse(raw?.toString().trim() ?? '') ??
        orcamentoValidadeDiasPadrao;
  }

  /// Texto padrão da observação que vai no rodapé do orçamento.
  static const String orcamentoObservacaoPadrao =
      'Este documento não substitui a nota fiscal e só se converte em venda '
      'após a aprovação do cliente.';

  /// Observação personalizada impressa no rodapé do orçamento.
  ///
  /// Fica em `configuracoes['orcamento_observacao']` (mesma coluna JSONB da
  /// validade, já sincronizada com a nuvem). `null` = usa o texto padrão.
  String? get orcamentoObservacao {
    final raw = configuracoes?['orcamento_observacao'];
    final texto = raw?.toString().trim() ?? '';
    return texto.isEmpty ? null : texto;
  }

  /// Chave PIX da empresa (para receber pagamentos).
  ///
  /// Fica em `configuracoes['chave_pix']` porque essa coluna JSONB já
  /// sincroniza entre banco local e nuvem — não precisa de migração de schema.
  String? get chavePix {
    final raw = configuracoes?['chave_pix'];
    final chave = raw?.toString().trim() ?? '';
    return chave.isEmpty ? null : chave;
  }

  /// Empresa matriz à qual esta empresa está vinculada como filial.
  ///
  /// Fica em `configuracoes['empresa_matriz_id']` porque essa coluna JSONB já
  /// sincroniza entre banco local e nuvem — não precisa de migração de schema.
  /// `null` significa que a empresa é independente (matriz do seu próprio grupo).
  String? get empresaMatrizId {
    final raw =
        configuracoes?['empresa_matriz_id'] ??
        configuracoes?['empresaMatrizId'];
    final idMatriz = raw?.toString().trim() ?? '';
    if (idMatriz.isEmpty || idMatriz == id) return null;
    return idMatriz;
  }

  /// Se esta empresa é filial de outra (tem uma matriz vinculada).
  bool get isFilial => empresaMatrizId != null;

  /// Se a empresa está permitindo sincronização com a nuvem.
  /// Útil para testes locais, falhas temporárias ou manutenção por empresa.
  bool get nuvemAtiva {
    final raw =
        configuracoes?['nuvem_ativa'] ??
        configuracoes?['nuvemAtiva'] ??
        configuracoes?['cloud_sync_ativa'] ??
        true;

    if (raw is bool) return raw;
    if (raw is String) return raw.toLowerCase() != 'false';
    return true;
  }

  /// Identificador curto para exibição (evita mostrar o UUID completo)
  String get idCurto => id.length > 10 ? id.substring(0, 10) : id;

  /// Últimos 8 caracteres do ID (para exibir o "final" do UUID)
  String get idFinal => id.length > 8 ? id.substring(id.length - 8) : id;

  /// Formas de pagamento personalizadas cadastradas para esta empresa.
  List<FormaPagamentoCustom> get formasPagamentoCustom {
    final raw = configuracoes?['formas_pagamento_custom'];
    // Lista sempre MUTÁVEL/growable: quem consome costuma fazer add/remove
    // (ex: tela de Editar Empresa). Um `const []` aqui estourava
    // "UnsupportedError: Cannot add" e a forma personalizada nunca salvava.
    if (raw is! List) return <FormaPagamentoCustom>[];
    return raw
        .whereType<Map>()
        .map((m) => FormaPagamentoCustom.fromMap(Map<String, dynamic>.from(m)))
        .toList();
  }

  /// Retorna as regras completas configuradas para um perfil de preço
  Map<String, dynamic>? getConfigPerfilPreco(String? perfil) {
    if (perfil == null ||
        configuracoes == null ||
        configuracoes!['perfis_preco'] == null) {
      return null;
    }

    final perfisList = configuracoes!['perfis_preco'] as List;
    for (var p in perfisList) {
      if (p is Map && p['nome'] == perfil) {
        return Map<String, dynamic>.from(p);
      }
    }
    return null;
  }

  /// Retorna o valor do modificador (desconto ou acréscimo) global para um determinado perfil
  double getModificadorPerfilValor(String? perfil) {
    final config = getConfigPerfilPreco(perfil);
    if (config != null &&
        (config['tipo'] == 'desconto' || config['tipo'] == 'acrescimo')) {
      return (config['valor'] as num?)?.toDouble() ?? 0.0;
    }
    return 0.0;
  }

  /// Retorna o tipo do modificador global ('desconto', 'acrescimo' ou 'fixo')
  String getModificadorPerfilTipo(String? perfil) {
    final config = getConfigPerfilPreco(perfil);
    return config?['tipo'] as String? ?? 'desconto';
  }

  /// Retorna o endereço completo formatado
  String get enderecoCompleto {
    final parts = <String>[];
    if (endereco != null && endereco!.isNotEmpty) {
      parts.add(endereco!);
      if (numero != null && numero!.isNotEmpty) {
        parts.add('nº $numero');
      }
      if (complemento != null && complemento!.isNotEmpty) {
        parts.add(complemento!);
      }
      if (bairro != null && bairro!.isNotEmpty) {
        parts.add(bairro!);
      }
      if (cidade != null && cidade!.isNotEmpty) {
        parts.add(cidade!);
      }
      if (estado != null && estado!.isNotEmpty) {
        parts.add(estado!);
      }
      if (cep != null && cep!.isNotEmpty) {
        parts.add('CEP: $cep');
      }
    }
    return parts.join(', ');
  }

  /// Cria uma cópia da empresa com campos atualizados
  Empresa copyWith({
    String? id,
    String? razaoSocial,
    String? nomeFantasia,
    String? cnpj,
    String? inscricaoEstadual,
    String? inscricaoMunicipal,
    int? crt,
    String? email,
    String? telefone,
    String? celular,
    String? site,
    String? endereco,
    String? numero,
    String? complemento,
    String? bairro,
    String? cidade,
    String? estado,
    String? cep,
    String? codigoIBGE,
    String? logoUrl,
    String? corPrimaria,
    String? corSecundaria,
    bool? ativo,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? slug,
    String? certificadoDigitalUrl,
    String? senhaCertificado,
    String? csc,
    String? cscIdToken,
    String? serieNFCe,
    bool? ambienteHomologacao,
    String? focusNFeToken,
    Map<String, dynamic>? configuracoes,
    List<String>? perfisDePreco,
    Set<String>? telasPermitidas,
    String? whatsappApiUrl,
    String? whatsappApiKey,
    String? whatsappInstanceName,
    String? whatsappTipo,
    bool? whatsappAtivo,
    bool? moduloPet,
    List<AdicionalProduto>? modelosAdicionais,
    String? emailContabilidade,
    bool? envioFiscalAutomatico,
    bool? incluirTaxaEntregaNfce,
    bool? incluirServicoGarcomNfce,
  }) {
    return Empresa(
      id: id ?? this.id,
      razaoSocial: razaoSocial ?? this.razaoSocial,
      nomeFantasia: nomeFantasia ?? this.nomeFantasia,
      cnpj: cnpj ?? this.cnpj,
      inscricaoEstadual: inscricaoEstadual ?? this.inscricaoEstadual,
      inscricaoMunicipal: inscricaoMunicipal ?? this.inscricaoMunicipal,
      crt: crt ?? this.crt,
      email: email ?? this.email,
      telefone: telefone ?? this.telefone,
      celular: celular ?? this.celular,
      site: site ?? this.site,
      endereco: endereco ?? this.endereco,
      numero: numero ?? this.numero,
      complemento: complemento ?? this.complemento,
      bairro: bairro ?? this.bairro,
      cidade: cidade ?? this.cidade,
      estado: estado ?? this.estado,
      cep: cep ?? this.cep,
      codigoIBGE: codigoIBGE ?? this.codigoIBGE,
      logoUrl: logoUrl ?? this.logoUrl,
      corPrimaria: corPrimaria ?? this.corPrimaria,
      corSecundaria: corSecundaria ?? this.corSecundaria,
      ativo: ativo ?? this.ativo,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      slug: slug ?? this.slug,
      certificadoDigitalUrl:
          certificadoDigitalUrl ?? this.certificadoDigitalUrl,
      senhaCertificado: senhaCertificado ?? this.senhaCertificado,
      csc: csc ?? this.csc,
      cscIdToken: cscIdToken ?? this.cscIdToken,
      serieNFCe: serieNFCe ?? this.serieNFCe,
      ambienteHomologacao: ambienteHomologacao ?? this.ambienteHomologacao,
      focusNFeToken: focusNFeToken ?? this.focusNFeToken,
      configuracoes: configuracoes != null
          ? (this.configuracoes != null
                ? (Map<String, dynamic>.from(this.configuracoes!)
                    ..addAll(configuracoes))
                : configuracoes)
          : this.configuracoes,
      perfisDePreco: perfisDePreco ?? this.perfisDePreco,
      telasPermitidas: telasPermitidas ?? this.telasPermitidas,
      whatsappApiUrl: whatsappApiUrl ?? this.whatsappApiUrl,
      whatsappApiKey: whatsappApiKey ?? this.whatsappApiKey,
      whatsappInstanceName: whatsappInstanceName ?? this.whatsappInstanceName,
      whatsappTipo: whatsappTipo ?? this.whatsappTipo,
      whatsappAtivo: whatsappAtivo ?? this.whatsappAtivo,
      moduloPet: moduloPet ?? this.moduloPet,
      modelosAdicionais: modelosAdicionais ?? this.modelosAdicionais,
      emailContabilidade: emailContabilidade ?? this.emailContabilidade,
      envioFiscalAutomatico:
          envioFiscalAutomatico ?? this.envioFiscalAutomatico,
      incluirTaxaEntregaNfce:
          incluirTaxaEntregaNfce ?? this.incluirTaxaEntregaNfce,
      incluirServicoGarcomNfce:
          incluirServicoGarcomNfce ?? this.incluirServicoGarcomNfce,
    );
  }

  factory Empresa.fromMap(Map<String, dynamic> map) {
    // Helper para suportar tanto camelCase (localStorage) quanto snake_case (PostgreSQL)
    String? getString(String camelCase, String snakeCase) {
      return map[camelCase] ?? map[snakeCase];
    }

    bool? getBool(String camelCase, String snakeCase, bool defaultValue) {
      final val = map[camelCase] ?? map[snakeCase];
      if (val == null) return defaultValue;
      if (val is bool) return val;
      return val.toString().toLowerCase() == 'true';
    }

    DateTime getDateTime(String camelCase, String snakeCase) {
      final val = map[camelCase] ?? map[snakeCase];
      if (val == null) return DateTime.now();
      if (val is DateTime) return val;
      return DateTime.parse(val.toString());
    }

    return Empresa(
      id: map['id']?.toString() ?? '',
      razaoSocial: getString('razaoSocial', 'razao_social') ?? '',
      nomeFantasia: getString('nomeFantasia', 'nome_fantasia'),
      cnpj: getString('cnpj', 'cnpj'),
      inscricaoEstadual: getString('inscricaoEstadual', 'inscricao_estadual'),
      inscricaoMunicipal: getString(
        'inscricaoMunicipal',
        'inscricao_municipal',
      ),
      crt: map['crt'] != null
          ? (map['crt'] is int
                ? map['crt'] as int
                : int.tryParse(map['crt'].toString()))
          : (map['regime_tributario'] != null
                ? _converterRegimeTributarioParaCRT(
                    map['regime_tributario'].toString(),
                  )
                : null),
      slug: (map['slug'] != null && map['slug'].toString().trim().isNotEmpty)
          ? map['slug'].toString()
          : gerarSlug(
              getString('nomeFantasia', 'nome_fantasia') ??
                  getString('razaoSocial', 'razao_social') ??
                  '',
            ),
      email: getString('email', 'email'),
      telefone: getString('telefone', 'telefone'),
      celular: getString('celular', 'celular'),
      site: getString('site', 'site'),
      endereco: getString('endereco', 'endereco'),
      numero: getString('numero', 'numero'),
      complemento: getString('complemento', 'complemento'),
      bairro: getString('bairro', 'bairro'),
      cidade: getString('cidade', 'cidade'),
      estado: getString('estado', 'estado'),
      cep: getString('cep', 'cep'),
      codigoIBGE: getString('codigoIBGE', 'codigo_ibge'),
      logoUrl: getString('logoUrl', 'logo_url'),
      corPrimaria: getString('corPrimaria', 'cor_primaria'),
      corSecundaria: getString('corSecundaria', 'cor_secundaria'),
      ativo: getBool('ativo', 'ativo', true) ?? true,
      createdAt: getDateTime('createdAt', 'created_at'),
      updatedAt: getDateTime('updatedAt', 'updated_at'),
      certificadoDigitalUrl: getString(
        'certificadoDigitalUrl',
        'certificado_digital_url',
      ),
      senhaCertificado: getString('senhaCertificado', 'senha_certificado'),
      csc: getString('csc', 'csc'),
      cscIdToken: getString('cscIdToken', 'csc_id_token'),
      serieNFCe: getString('serieNFCe', 'serie_nfce'),
      ambienteHomologacao:
          getBool('ambienteHomologacao', 'ambiente_homologacao', true) ?? true,
      focusNFeToken: getString('focusNFeToken', 'focus_nfe_token'),
      configuracoes: map['configuracoes'] != null
          ? Map<String, dynamic>.from(map['configuracoes'])
          : null,
      perfisDePreco: () {
        // Prioridade 1: extrair nomes de configuracoes['perfis_preco']
        final perfisList = map['configuracoes']?['perfis_preco'];
        if (perfisList is List && perfisList.isNotEmpty) {
          return perfisList
              .map((e) {
                if (e is Map) return e['nome']?.toString() ?? '';
                return e.toString(); // fallback se for string simples
              })
              .where((n) => n.isNotEmpty)
              .toList();
        }
        // Prioridade 2: campo perfisDePreco direto
        if (map['perfisDePreco'] is List)
          return List<String>.from(map['perfisDePreco']);
        if (map['perfis_de_preco'] is List)
          return List<String>.from(map['perfis_de_preco']);
        return <String>[];
      }(),
      telasPermitidas: map['telasPermitidas'] != null
          ? Set<String>.from(map['telasPermitidas'])
          : null,
      whatsappApiUrl: getString('whatsappApiUrl', 'whatsapp_api_url'),
      whatsappApiKey: getString('whatsappApiKey', 'whatsapp_api_key'),
      whatsappInstanceName: getString(
        'whatsappInstanceName',
        'whatsapp_instance_name',
      ),
      whatsappTipo: getString('whatsappTipo', 'whatsapp_tipo') ?? 'evolution',
      whatsappAtivo: getBool('whatsappAtivo', 'whatsapp_ativo', false) ?? false,
      moduloPet: getBool('moduloPet', 'modulo_pet', false) ?? false,
      modelosAdicionais:
          ((map['modelosAdicionais'] ?? map['modelos_adicionais']) as List?)
              ?.map((e) => AdicionalProduto.fromMap(e as Map<String, dynamic>))
              .toList() ??
          [],
      emailContabilidade: getString(
        'emailContabilidade',
        'email_contabilidade',
      ),
      envioFiscalAutomatico:
          getBool('envioFiscalAutomatico', 'envio_fiscal_automatico', false) ??
          false,
      incluirTaxaEntregaNfce:
          getBool(
            'incluirTaxaEntregaNfce',
            'incluir_taxa_entrega_nfce',
            true,
          ) ??
          true,
      incluirServicoGarcomNfce:
          getBool(
            'incluirServicoGarcomNfce',
            'incluir_servico_garcom_nfce',
            true,
          ) ??
          true,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'razao_social': razaoSocial,
      'razaoSocial': razaoSocial,
      'nome_fantasia': nomeFantasia,
      'nomeFantasia': nomeFantasia,
      'cnpj': cnpj,
      'crt': crt,
      'email': email,
      'telefone': telefone,
      'celular': celular,
      'site': site,
      'endereco': endereco,
      'numero': numero,
      'complemento': complemento,
      'bairro': bairro,
      'cidade': cidade,
      'estado': estado,
      'cep': cep,
      'ativo': ativo,
      'slug': slug,
      'created_at': createdAt.toIso8601String(),
      'updated_at': updatedAt.toIso8601String(),
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
      'configuracoes': configuracoes,
      'telas_permitidas': telasPermitidas?.toList(),
      'telasPermitidas': telasPermitidas?.toList(),
      'perfisDePreco': perfisDePreco, // backup caso configuracoes seja nulo
      // Colunas camelCase que existem no Supabase:
      'inscricaoEstadual': inscricaoEstadual,
      'inscricaoMunicipal': inscricaoMunicipal,
      'codigoIBGE': codigoIBGE,
      'logoUrl': logoUrl,
      'corPrimaria': corPrimaria,
      'corSecundaria': corSecundaria,
      'whatsappApiUrl': whatsappApiUrl,
      'whatsappApiKey': whatsappApiKey,
      'whatsappInstanceName': whatsappInstanceName,
      'whatsappTipo': whatsappTipo,
      'whatsappAtivo': whatsappAtivo,
      'moduloPet': moduloPet,
      'modelosAdicionais': modelosAdicionais.map((e) => e.toMap()).toList(),
      'emailContabilidade': emailContabilidade,
      'envioFiscalAutomatico': envioFiscalAutomatico,
      'incluirTaxaEntregaNfce': incluirTaxaEntregaNfce,
      'incluirServicoGarcomNfce': incluirServicoGarcomNfce,

      // Campos de NFC-e/certificado:
      'certificadoDigitalUrl': certificadoDigitalUrl,
      'senhaCertificado': senhaCertificado,
      'senha_certificado': senhaCertificado,
      'csc': csc,
      'cscIdToken': cscIdToken,
      'serieNFCe': serieNFCe,
      'ambienteHomologacao': ambienteHomologacao,
      'focusNFeToken': focusNFeToken,
    };
  }

  /// Converte regime tributário antigo (String) para CRT (int) - compatibilidade
  static int? _converterRegimeTributarioParaCRT(String? regime) {
    if (regime == null || regime.isEmpty) return null;
    final regimeLower = regime.toLowerCase();
    if (regimeLower.contains('simples nacional') &&
        regimeLower.contains('excesso')) {
      return 2;
    } else if (regimeLower.contains('simples nacional')) {
      return 1;
    } else if (regimeLower.contains('normal') ||
        regimeLower.contains('presumido') ||
        regimeLower.contains('real')) {
      return 3;
    }
    return null;
  }

  /// Retorna a descrição do CRT
  String? get crtDescricao {
    switch (crt) {
      case 1:
        return 'Simples Nacional';
      case 2:
        return 'Simples Nacional - Excesso de Sublimite';
      case 3:
        return 'Regime Normal';
      default:
        return null;
    }
  }

  /// Verifica se uma tela pode ser acessada
  /// Retorna true se telasPermitidas for null (todas permitidas) ou se a tela estiver na lista
  bool podeAcessarTela(String codigoTela) {
    if (telasPermitidas == null) {
      return true; // Se não especificado, todas as telas são permitidas
    }
    return telasPermitidas!.contains(codigoTela);
  }

  /// Verifica se a empresa está inadimplente baseado na recorrência mensal
  bool get isInadimplenteRecorrente {
    final configs = configuracoes;
    if (configs == null) return false;

    // 1. Bloqueio manual direto
    if (configs['bloqueado'] == true || configs['bloqueado'] == 'true') {
      return true;
    }
    // 2. Bloqueio por status inadimplente
    if (configs['status_pagamento'] == 'inadimplente') {
      return true;
    }

    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);

    // 3. Obter o dia do vencimento mensal (extrai dia do mês)
    int? diaVencimento;
    final dataCobrancaStr = configs['data_cobranca'] ?? configs['dataCobranca'];
    if (dataCobrancaStr != null &&
        dataCobrancaStr.toString().trim().isNotEmpty) {
      final str = dataCobrancaStr.toString().trim();
      final parsedDate = DateTime.tryParse(str);
      if (parsedDate != null) {
        diaVencimento = parsedDate.day;
      } else {
        diaVencimento = int.tryParse(str);
      }
    }

    // Se o status do pagamento estiver como pendente e sem confirmação do mês -> bloqueia
    if (configs['status_pagamento'] == 'pendente') {
      final ultimoMesPago = configs['ultimo_mes_pago']?.toString();
      final mesAtualStr =
          '${agora.year}-${agora.month.toString().padLeft(2, '0')}';
      if (ultimoMesPago == null || ultimoMesPago.compareTo(mesAtualStr) < 0) {
        return true;
      }
    }

    if (diaVencimento != null && diaVencimento > 0) {
      // Competência necessária:
      // Se a data de hoje já é maior ou igual ao dia de vencimento (ex: hoje = 23, vencimento = 22):
      // exige que a competência do MÊS ATUAL (ex: '2026-07') tenha o OK de pagamento!
      // Se a data de hoje é menor que o dia de vencimento (ex: hoje = 10, vencimento = 22):
      // exige que o MÊS ANTERIOR (ex: '2026-06') tenha o OK de pagamento!
      String mesCompetenciaNecessario;
      if (hoje.day < diaVencimento) {
        final mesPassado = DateTime(hoje.year, hoje.month - 1, 1);
        final stringMes = mesPassado.month.toString().padLeft(2, '0');
        mesCompetenciaNecessario = '${mesPassado.year}-$stringMes';
      } else {
        final stringMes = hoje.month.toString().padLeft(2, '0');
        mesCompetenciaNecessario = '${hoje.year}-$stringMes';
      }

      final ultimoMesPago = configs['ultimo_mes_pago']?.toString();

      // Sem o OK de pagamento (ultimo_mes_pago < mesCompetenciaNecessario) -> BLOQUEIA!
      if (ultimoMesPago == null ||
          ultimoMesPago.compareTo(mesCompetenciaNecessario) < 0) {
        return true;
      }
    }

    return false;
  }

  /// Limite padrão de dias sem internet antes de exigir a chave de liberação.
  static const int limiteDiasOfflinePadrao = 7;

  /// Gera um novo código de liberação offline no padrão `EXO-XXXXXXXX`.
  ///
  /// É a licença que o suporte entrega ao cliente quando ele passa do limite de
  /// dias sem internet. A validação é só comparação de texto (a tela de bloqueio
  /// compara com `configuracoes['codigo_liberacao_offline']`), então o código
  /// não carrega assinatura nem validade — gerar um novo invalida o anterior.
  ///
  /// [agora] existe para deixar a geração determinística nos testes.
  static String gerarCodigoLiberacaoOffline({DateTime? agora}) {
    final base = (agora ?? DateTime.now()).millisecondsSinceEpoch;
    return 'EXO-${base.toRadixString(36).toUpperCase()}';
  }

  /// Decide o código que deve ser gravado na empresa: mantém o que já foi
  /// informado (normalizado como a tela de bloqueio compara) e gera um novo
  /// quando nada foi informado. É o que a tela de empresa salva.
  static String normalizarCodigoLiberacaoOffline(String? informado) {
    final texto = (informado ?? '').trim();
    return texto.isEmpty ? gerarCodigoLiberacaoOffline() : texto.toUpperCase();
  }

  /// Dias que a empresa pode ficar sem sincronizar online antes de exigir a
  /// chave de liberação offline. É configurável por empresa em
  /// `configuracoes['limite_dias_offline']`; quando ausente/inválido usa
  /// [limiteDiasOfflinePadrao].
  int get limiteDiasOffline {
    final bruto = configuracoes?['limite_dias_offline'];
    if (bruto == null) return limiteDiasOfflinePadrao;
    // O valor pode vir como int, double (JSON/Supabase) ou String.
    final numero = bruto is num
        ? bruto.round()
        : int.tryParse(bruto.toString().trim());
    if (numero == null || numero <= 0) return limiteDiasOfflinePadrao;
    return numero;
  }

  /// Verifica se há algum motivo de bloqueio (Inadimplência, excesso de dias
  /// offline ou relógio alterado).
  ///
  /// [limiteDiasOffline] permite forçar um limite específico; quando omitido,
  /// usa o limite configurado da própria empresa (`limiteDiasOffline`).
  MotivoBloqueioEmpresa verificarMotivoBloqueio({
    DateTime? ultimaValidacaoOnline,
    DateTime? ultimaDataExecucao,
    int? limiteDiasOffline,
  }) {
    final limiteEfetivo = limiteDiasOffline ?? this.limiteDiasOffline;
    // 1. Anti-Adulteração de Relógio do Sistema (voltar data)
    if (ultimaDataExecucao != null) {
      final agora = DateTime.now();
      if (agora.isBefore(
        ultimaDataExecucao.subtract(const Duration(minutes: 5)),
      )) {
        return MotivoBloqueioEmpresa.relogioAdulterado;
      }
    }

    // 2. Inadimplência ou vencimento no cache local
    if (isInadimplenteRecorrente) {
      return MotivoBloqueioEmpresa.inadimplente;
    }

    // 3. Excesso de dias sem sincronização online
    if (ultimaValidacaoOnline != null) {
      final diferencaDias = DateTime.now()
          .difference(ultimaValidacaoOnline)
          .inDays;
      if (diferencaDias > limiteEfetivo) {
        return MotivoBloqueioEmpresa.excessoDiasOffline;
      }
    }

    return MotivoBloqueioEmpresa.nenhum;
  }

  /// Retorna o número de dias restantes para o vencimento recorrente
  /// Retorna -1 se não houver vencimento configurado
  int get diasRestantesVencimentoRecorrente {
    final configs = configuracoes;
    if (configs == null) return -1;

    final dataCobrancaStr = configs['data_cobranca'] ?? configs['dataCobranca'];
    if (dataCobrancaStr == null) return -1;

    final dataCobrancaOriginal = DateTime.tryParse(dataCobrancaStr.toString());
    if (dataCobrancaOriginal == null) return -1;

    final agora = DateTime.now();
    final hoje = DateTime(agora.year, agora.month, agora.day);

    // Se o primeiro vencimento ainda é no futuro
    if (hoje.isBefore(dataCobrancaOriginal)) {
      return dataCobrancaOriginal.difference(hoje).inDays;
    }

    // Caso contrário, calcula o dia do vencimento deste mês
    int diaVencimento = dataCobrancaOriginal.day;
    DateTime vencimentoDesteMes = DateTime(
      hoje.year,
      hoje.month,
      diaVencimento,
    );

    // Se o vencimento deste mês já passou, o próximo vencimento é no mês seguinte
    if (vencimentoDesteMes.isBefore(hoje)) {
      vencimentoDesteMes = DateTime(hoje.year, hoje.month + 1, diaVencimento);
    }

    return vencimentoDesteMes.difference(hoje).inDays;
  }

  /// Gera um slug a partir de um texto (ex: "Exodo Systems" -> "exodo-systems")
  static String gerarSlug(String texto) {
    if (texto.isEmpty) return 'loja';

    // Converter para minúsculas
    String slug = texto.toLowerCase();

    // Remover acentos e caracteres especiais comuns no Brasil
    slug = slug
        .replaceAll(RegExp(r'[áàâãä]'), 'a')
        .replaceAll(RegExp(r'[éèêë]'), 'e')
        .replaceAll(RegExp(r'[íìîï]'), 'i')
        .replaceAll(RegExp(r'[óòôõö]'), 'o')
        .replaceAll(RegExp(r'[úùûü]'), 'u')
        .replaceAll(RegExp(r'[ç]'), 'c')
        .replaceAll(RegExp(r'[ñ]'), 'n');

    // Remover qualquer outro caractere que não seja letra, número, espaço ou hífen
    slug = slug.replaceAll(RegExp(r'[^a-z0-9\s-]'), '');

    // Substituir espaços e múltiplos hífens por um único hífen
    slug = slug.replaceAll(RegExp(r'[\s-]+'), '-');

    // Remover hífens no início e fim
    slug = slug.replaceAll(RegExp(r'^-+|-+$'), '');

    // Se ficou vazio, usar "loja"
    if (slug.isEmpty) return 'loja';

    return slug.trim();
  }
}

/// Enum para representar o motivo do bloqueio da empresa
enum MotivoBloqueioEmpresa {
  nenhum,
  inadimplente,
  excessoDiasOffline,
  relogioAdulterado,
}
