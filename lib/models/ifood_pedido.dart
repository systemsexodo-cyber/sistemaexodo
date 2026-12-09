import 'package:uuid/uuid.dart';

import 'package:sistema_exodo_novo/models/adicional_produto.dart';
import 'package:sistema_exodo_novo/models/delivery_info.dart';
import 'package:sistema_exodo_novo/models/forma_pagamento.dart';
import 'package:sistema_exodo_novo/models/item_pedido.dart';
import 'package:sistema_exodo_novo/models/pedido.dart';

/// Namespace fixo usado para gerar um id local determinístico a partir do
/// `order_id` do iFood. Assim, importar o mesmo pedido duas vezes gera o mesmo
/// `Pedido.id` e o DataService não cria duplicata.
const String _ifoodNamespace = 'c5a8f2d4-1b7e-4e2a-9f3c-6d1e8b4a7c20';

String _texto(dynamic valor) {
  if (valor == null) return '';
  return valor.toString().trim();
}

String? _textoNulo(dynamic valor) {
  final texto = _texto(valor);
  return texto.isEmpty ? null : texto;
}

double _dinheiro(dynamic valor) {
  if (valor == null) return 0.0;
  if (valor is num) return valor.toDouble();
  if (valor is String) {
    return double.tryParse(valor.replaceAll(',', '.')) ?? 0.0;
  }
  return 0.0;
}

bool _booleano(dynamic valor) {
  if (valor is bool) return valor;
  if (valor is num) return valor != 0;
  if (valor is String) {
    final texto = valor.toLowerCase().trim();
    return texto == 'true' || texto == '1' || texto == 'sim';
  }
  return false;
}

DateTime? _data(dynamic valor) {
  if (valor == null) return null;
  if (valor is DateTime) return valor;
  return DateTime.tryParse(valor.toString());
}

Map<String, dynamic> _mapa(dynamic valor) {
  if (valor is Map<String, dynamic>) return valor;
  if (valor is Map) {
    return valor.map((chave, conteudo) => MapEntry(chave.toString(), conteudo));
  }
  return const <String, dynamic>{};
}

List<Map<String, dynamic>> _listaDeMapas(dynamic valor) {
  if (valor is! List) return const <Map<String, dynamic>>[];
  return valor.whereType<Map>().map(_mapa).toList();
}

String _formatarDataHora(DateTime? data) {
  if (data == null) return '';
  final local = data.toLocal();
  String doisDigitos(int n) => n.toString().padLeft(2, '0');
  return '${doisDigitos(local.day)}/${doisDigitos(local.month)} '
      '${doisDigitos(local.hour)}:${doisDigitos(local.minute)}';
}

/// Cliente do pedido iFood.
class IfoodCliente {
  final String? id;
  final String nome;
  final String? telefone;
  final String? documento;

  const IfoodCliente({
    this.id,
    required this.nome,
    this.telefone,
    this.documento,
  });

  factory IfoodCliente.fromMap(Map<String, dynamic> map) {
    return IfoodCliente(
      id: _textoNulo(map['id']),
      nome: _texto(map['nome']).isEmpty ? 'Cliente iFood' : _texto(map['nome']),
      telefone: _textoNulo(map['telefone']),
      documento: _textoNulo(map['documento']),
    );
  }
}

/// Endereço de entrega normalizado pelo backend.
class IfoodEndereco {
  final String? formatado;
  final String? logradouro;
  final String? numero;
  final String? complemento;
  final String? bairro;
  final String? cidade;
  final String? uf;
  final String? cep;
  final String? referencia;

  const IfoodEndereco({
    this.formatado,
    this.logradouro,
    this.numero,
    this.complemento,
    this.bairro,
    this.cidade,
    this.uf,
    this.cep,
    this.referencia,
  });

  factory IfoodEndereco.fromMap(Map<String, dynamic> map) {
    return IfoodEndereco(
      formatado: _textoNulo(map['formatado']),
      logradouro: _textoNulo(map['logradouro']),
      numero: _textoNulo(map['numero']),
      complemento: _textoNulo(map['complemento']),
      bairro: _textoNulo(map['bairro']),
      cidade: _textoNulo(map['cidade']),
      uf: _textoNulo(map['uf']),
      cep: _textoNulo(map['cep']),
      referencia: _textoNulo(map['referencia']),
    );
  }

  /// Endereço em uma linha, priorizando o texto formatado do iFood.
  String get linhaUnica {
    if (formatado != null && formatado!.isNotEmpty) return formatado!;
    final partes = <String>[
      ?logradouro,
      ?numero,
      ?complemento,
      ?bairro,
      ?cidade,
      ?uf,
    ];
    return partes.join(', ');
  }
}

/// Dados de entrega/retirada do iFood.
class IfoodEntrega {
  final String? modo;
  final DateTime? previsao;
  final String? codigoRetirada;
  final String? entreguePor;

  const IfoodEntrega({
    this.modo,
    this.previsao,
    this.codigoRetirada,
    this.entreguePor,
  });

  factory IfoodEntrega.fromMap(Map<String, dynamic> map) {
    return IfoodEntrega(
      modo: _textoNulo(map['modo']),
      previsao: _data(map['previsao']),
      codigoRetirada: _textoNulo(map['codigo_retirada']),
      entreguePor: _textoNulo(map['entregue_por']),
    );
  }

  bool get ehEntrega {
    final valor = (modo ?? '').toUpperCase();
    return valor.contains('DELIVERY') || valor.contains('ENTREGA');
  }

  String? get previsaoFormatada {
    if (previsao == null) return null;
    return _formatarDataHora(previsao);
  }
}

/// Adicional/opção de um item do iFood.
class IfoodAdicional {
  final String? id;
  final String nome;
  final double quantidade;
  final double preco;

  const IfoodAdicional({
    this.id,
    required this.nome,
    this.quantidade = 1,
    this.preco = 0,
  });

  factory IfoodAdicional.fromMap(Map<String, dynamic> map) {
    return IfoodAdicional(
      id: _textoNulo(map['id']),
      nome: _texto(map['nome']).isEmpty ? 'Adicional' : _texto(map['nome']),
      quantidade: _dinheiro(map['quantidade']),
      preco: _dinheiro(map['preco']),
    );
  }
}

/// Item do pedido iFood.
class IfoodItem {
  final String? id;
  final String nome;
  final double quantidade;
  final double precoUnitario;
  final double precoTotal;
  final String? observacoes;
  final List<IfoodAdicional> adicionais;

  const IfoodItem({
    this.id,
    required this.nome,
    this.quantidade = 1,
    this.precoUnitario = 0,
    this.precoTotal = 0,
    this.observacoes,
    this.adicionais = const [],
  });

  factory IfoodItem.fromMap(Map<String, dynamic> map) {
    final quantidade = _dinheiro(map['quantidade']);
    return IfoodItem(
      id: _textoNulo(map['id']),
      nome: _texto(map['nome']).isEmpty ? 'Item iFood' : _texto(map['nome']),
      quantidade: quantidade <= 0 ? 1 : quantidade,
      precoUnitario: _dinheiro(map['preco_unitario']),
      precoTotal: _dinheiro(map['preco_total']),
      observacoes: _textoNulo(map['observacoes']),
      adicionais: _listaDeMapas(map['adicionais'])
          .map(IfoodAdicional.fromMap)
          .toList(),
    );
  }

  /// Preço unitário que faz o total do item bater com o total informado pelo
  /// iFood (os adicionais já vêm embutidos no `preco_total`).
  double get precoUnitarioEfetivo {
    if (precoTotal > 0 && quantidade > 0) {
      return precoTotal / quantidade;
    }
    return precoUnitario;
  }
}

/// Uma forma de pagamento informada pelo iFood.
class IfoodMetodoPagamento {
  final String? metodo;
  final String? tipo;
  final double valor;
  final String? bandeira;
  final double trocoPara;
  final bool prepago;

  const IfoodMetodoPagamento({
    this.metodo,
    this.tipo,
    this.valor = 0,
    this.bandeira,
    this.trocoPara = 0,
    this.prepago = false,
  });

  factory IfoodMetodoPagamento.fromMap(Map<String, dynamic> map) {
    return IfoodMetodoPagamento(
      metodo: _textoNulo(map['metodo']),
      tipo: _textoNulo(map['tipo']),
      valor: _dinheiro(map['valor']),
      bandeira: _textoNulo(map['bandeira']),
      trocoPara: _dinheiro(map['troco_para']),
      prepago: _booleano(map['prepago']),
    );
  }

  String get rotulo {
    final partes = <String>[
      ?metodo,
      if (tipo != null && tipo != metodo) tipo!,
      ?bandeira,
    ];
    return partes.isEmpty ? 'iFood' : partes.join(' • ');
  }

  TipoPagamento get tipoLocal {
    final bruto = '${metodo ?? ''} ${tipo ?? ''} ${bandeira ?? ''}'.toUpperCase();
    if (bruto.contains('PIX')) return TipoPagamento.pix;
    if (bruto.contains('DEBIT')) return TipoPagamento.cartaoDebito;
    if (bruto.contains('CREDIT')) return TipoPagamento.cartaoCredito;
    if (bruto.contains('CASH') || bruto.contains('DINHEIRO')) {
      return TipoPagamento.dinheiro;
    }
    if (bruto.contains('MEAL') ||
        bruto.contains('FOOD') ||
        bruto.contains('VOUCHER') ||
        bruto.contains('ALIMENT')) {
      return TipoPagamento.alimentacao;
    }
    if (bruto.contains('TRANSFER')) return TipoPagamento.transferencia;
    return TipoPagamento.outro;
  }
}

/// Bloco de pagamentos do pedido.
class IfoodPagamentos {
  final double prepago;
  final double pendente;
  final List<IfoodMetodoPagamento> metodos;

  const IfoodPagamentos({
    this.prepago = 0,
    this.pendente = 0,
    this.metodos = const [],
  });

  factory IfoodPagamentos.fromMap(Map<String, dynamic> map) {
    return IfoodPagamentos(
      prepago: _dinheiro(map['prepago']),
      pendente: _dinheiro(map['pendente']),
      metodos: _listaDeMapas(map['metodos'])
          .map(IfoodMetodoPagamento.fromMap)
          .toList(),
    );
  }
}

/// Totais do pedido iFood.
class IfoodTotais {
  final double subtotal;
  final double taxaEntrega;
  final double desconto;
  final double total;

  const IfoodTotais({
    this.subtotal = 0,
    this.taxaEntrega = 0,
    this.desconto = 0,
    this.total = 0,
  });

  factory IfoodTotais.fromMap(Map<String, dynamic> map) {
    return IfoodTotais(
      subtotal: _dinheiro(map['subtotal']),
      taxaEntrega: _dinheiro(map['taxa_entrega']),
      desconto: _dinheiro(map['desconto']),
      total: _dinheiro(map['total']),
    );
  }
}

/// Pedido do iFood no contrato normalizado do backend.
class IfoodPedido {
  final String orderId;
  final String? displayId;
  final String empresaId;
  final String? merchantId;
  final String situacao;
  final String statusSugerido;
  final bool importado;
  final DateTime? criadoEm;
  final DateTime? atualizadoEm;
  final IfoodCliente cliente;
  final IfoodEndereco? endereco;
  final IfoodEntrega entrega;
  final List<IfoodItem> itens;
  final IfoodPagamentos pagamentos;
  final IfoodTotais totais;
  final String? observacoes;
  final String? extraInfo;

  const IfoodPedido({
    required this.orderId,
    this.displayId,
    this.empresaId = '',
    this.merchantId,
    this.situacao = 'pendente',
    this.statusSugerido = 'Pendente',
    this.importado = false,
    this.criadoEm,
    this.atualizadoEm,
    this.cliente = const IfoodCliente(nome: 'Cliente iFood'),
    this.endereco,
    this.entrega = const IfoodEntrega(),
    this.itens = const [],
    this.pagamentos = const IfoodPagamentos(),
    this.totais = const IfoodTotais(),
    this.observacoes,
    this.extraInfo,
  });

  /// Lê o objeto retornado por `/api/ifood/pedidos`.
  ///
  /// Aceita tanto o resumo da API (com o pedido normalizado em `pedido`)
  /// quanto o próprio pedido normalizado (usado em testes/importações).
  factory IfoodPedido.fromMap(Map<String, dynamic> map) {
    final normalizado = map['pedido'] is Map
        ? _mapa(map['pedido'])
        : map;

    final situacao = _texto(
      map['situacao'] ?? normalizado['situacao'],
    ).toLowerCase();

    return IfoodPedido(
      orderId: _texto(map['order_id'] ?? normalizado['order_id']),
      displayId: _textoNulo(map['display_id'] ?? normalizado['display_id']),
      empresaId: _texto(map['empresa_id'] ?? normalizado['empresa_id']),
      merchantId: _textoNulo(map['merchant_id'] ?? normalizado['merchant_id']),
      situacao: situacao.isEmpty ? 'pendente' : situacao,
      statusSugerido: _texto(
        map['status_sugerido'] ?? normalizado['status_sugerido'],
      ).isEmpty
          ? _statusLocal(situacao)
          : _texto(map['status_sugerido'] ?? normalizado['status_sugerido']),
      importado: _booleano(map['importado']),
      criadoEm: _data(map['criado_em'] ?? normalizado['criado_em']),
      atualizadoEm: _data(map['atualizado_em'] ?? normalizado['atualizado_em']),
      cliente: IfoodCliente.fromMap(_mapa(normalizado['cliente'])),
      endereco: normalizado['endereco'] is Map
          ? IfoodEndereco.fromMap(_mapa(normalizado['endereco']))
          : null,
      entrega: IfoodEntrega.fromMap(_mapa(normalizado['entrega'])),
      itens: _listaDeMapas(normalizado['itens']).map(IfoodItem.fromMap).toList(),
      pagamentos: IfoodPagamentos.fromMap(_mapa(normalizado['pagamentos'])),
      totais: IfoodTotais.fromMap(_mapa(normalizado['totais'])),
      observacoes: _textoNulo(normalizado['observacoes']),
      extraInfo: _textoNulo(normalizado['extra_info']),
    );
  }

  static String _statusLocal(String situacao) {
    switch (situacao.toLowerCase()) {
      case 'confirmado':
      case 'pronto':
      case 'despachado':
        return 'Em Andamento';
      case 'concluido':
        return 'Concluído';
      case 'cancelado':
        return 'Cancelado';
      case 'pendente':
      default:
        return 'Pendente';
    }
  }

  /// Id determinístico para o `Pedido` local.
  ///
  /// Inclui a empresa do backend para que a mesma loja iFood em integrações
  /// diferentes não gere colisão de id.
  String get idLocal {
    final empresa = empresaId.trim().isEmpty ? 'default' : empresaId.trim();
    return const Uuid().v5(
      _ifoodNamespace,
      'ifood:pedido:$empresa:$orderId',
    );
  }

  String get numeroExibicao =>
      (displayId == null || displayId!.isEmpty) ? orderId : displayId!;

  String get situacaoExibicao {
    switch (situacao) {
      case 'confirmado':
        return 'Confirmado';
      case 'pronto':
        return 'Pronto';
      case 'despachado':
        return 'Despachado';
      case 'concluido':
        return 'Concluído';
      case 'cancelado':
        return 'Cancelado';
      case 'pendente':
      default:
        return 'Pendente';
    }
  }

  double get totalEfetivo {
    if (totais.total > 0) return totais.total;
    return totais.subtotal + totais.taxaEntrega - totais.desconto;
  }

  int get quantidadeItens =>
      itens.fold<int>(0, (total, item) => total + item.quantidade.round());

  String get statusEntrega {
    switch (situacao) {
      case 'confirmado':
      case 'pronto':
        return 'Em Preparo';
      case 'despachado':
        return 'Em Transito';
      case 'concluido':
        return 'Entregue';
      case 'cancelado':
        return 'Cancelado';
      case 'pendente':
      default:
        return 'Pendente';
    }
  }

  /// Converte para o `Pedido` usado pelo Sistema Êxodo.
  Pedido paraPedido({required String numero}) {
    final produtos = <ItemPedido>[];

    for (var indice = 0; indice < itens.length; indice++) {
      final item = itens[indice];
      final produto = ItemPedido(
        id: item.id ?? '$idLocal-item-$indice',
        nome: item.nome,
        quantidade: item.quantidade,
        preco: item.precoUnitarioEfetivo,
        observacao: item.observacoes,
        adicionais: item.adicionais
            .map(
              (adicional) => AdicionalProduto(
                id: adicional.id ?? '$idLocal-item-$indice-adicional',
                nome: adicional.nome,
                preco: adicional.preco,
              ),
            )
            .toList(),
      );
      produtos.add(produto);
    }

    final subtotalItens = produtos.fold<double>(
      0,
      (total, item) => total + (item.preco * item.quantidade),
    );

    final pagamentosConvertidos = <PagamentoPedido>[];
    for (var indice = 0; indice < pagamentos.metodos.length; indice++) {
      final metodo = pagamentos.metodos[indice];
      final valor = metodo.valor > 0 ? metodo.valor : 0.0;
      final troco = metodo.trocoPara > 0 && metodo.trocoPara > valor
          ? metodo.trocoPara - valor
          : null;
      final tipo = metodo.tipoLocal;
      pagamentosConvertidos.add(
        PagamentoPedido(
          id: '$idLocal-pagamento-$indice',
          tipo: tipo,
          nomeForma: tipo == TipoPagamento.outro ? metodo.rotulo : null,
          valor: valor,
          recebido: metodo.prepago,
          valorRecebido: metodo.trocoPara > 0 ? metodo.trocoPara : null,
          troco: troco,
          observacao: 'Pagamento informado pelo iFood (${metodo.rotulo})',
        ),
      );
    }

    final total = totalEfetivo;
    if (pagamentosConvertidos.isEmpty && total > 0) {
      pagamentosConvertidos.add(
        PagamentoPedido(
          id: '$idLocal-pagamento-0',
          tipo: TipoPagamento.outro,
          nomeForma: 'iFood',
          valor: total,
          recebido: pagamentos.prepago >= total - 0.01 && pagamentos.prepago > 0,
          observacao: 'Pagamento não detalhado pelo iFood',
        ),
      );
    }

    final enderecoConvertido = endereco == null
        ? null
        : DeliveryInfo(
            id: '$idLocal-entrega',
            enderecoId: '',
            logradouro: endereco!.logradouro ??
                endereco!.formatado ??
                'Endereço iFood',
            numero: endereco!.numero ?? '',
            bairro: endereco!.bairro ?? '',
            cidade: endereco!.cidade ?? '',
            uf: endereco!.uf ?? '',
            cep: endereco!.cep,
            taxaEntrega: totais.taxaEntrega,
            valorParaTroco: pagamentos.metodos.fold<double>(
              0,
              (maior, metodo) =>
                  metodo.trocoPara > maior ? metodo.trocoPara : maior,
            ),
            status: statusEntrega,
            observacoes: endereco!.complemento ?? endereco!.referencia,
            previsaoEntrega: entrega.previsaoFormatada,
            dataPedido: criadoEm,
          );

    final observacoesPartes = <String>[
      if (observacoes != null && observacoes!.trim().isNotEmpty)
        observacoes!.trim(),
      if (extraInfo != null &&
          extraInfo!.trim().isNotEmpty &&
          extraInfo!.trim() != observacoes?.trim())
        extraInfo!.trim(),
      if (entrega.codigoRetirada != null &&
          entrega.codigoRetirada!.trim().isNotEmpty)
        'Código de retirada: ${entrega.codigoRetirada}',
      'Pedido iFood #$numeroExibicao ($orderId)',
    ];

    final descontoEfetivo = totais.total > 0
        ? (subtotalItens + totais.taxaEntrega - totais.total)
              .clamp(0.0, double.infinity)
              .toDouble()
        : totais.desconto;

    final agora = DateTime.now();
    return Pedido(
      id: idLocal,
      numero: numero,
      clienteNome: cliente.nome,
      clienteTelefone: cliente.telefone,
      clienteEndereco: endereco?.linhaUnica,
      clienteCpfCnpj: cliente.documento,
      origem: 'iFood',
      origemEcommerce: false,
      dataPedido: criadoEm ?? agora,
      status: statusSugerido,
      recebido: false,
      total: total,
      descontoTotal: descontoEfetivo,
      acrescimoTotal: 0,
      observacoes: observacoesPartes.join('\n'),
      produtos: produtos,
      servicos: const [],
      pagamentos: pagamentosConvertidos,
      deliveryInfo: enderecoConvertido,
      createdAt: criadoEm ?? agora,
      updatedAt: atualizadoEm ?? agora,
      senha: displayId,
    );
  }
}

/// Estado de uma integração ativa no backend.
class IfoodIntegracaoStatus {
  final String empresaId;
  final String merchantId;
  final String ambiente;
  final bool ativo;
  final bool autoConfirmar;
  final String? ultimoPoll;
  final String? ultimoErro;
  final Map<String, int> pedidos;

  const IfoodIntegracaoStatus({
    required this.empresaId,
    required this.merchantId,
    this.ambiente = '',
    this.ativo = true,
    this.autoConfirmar = true,
    this.ultimoPoll,
    this.ultimoErro,
    this.pedidos = const {},
  });

  factory IfoodIntegracaoStatus.fromMap(Map<String, dynamic> map) {
    final pedidosBrutos = _mapa(map['pedidos']);
    return IfoodIntegracaoStatus(
      empresaId: _texto(map['empresa_id']),
      merchantId: _texto(map['merchant_id']),
      ambiente: _texto(map['ambiente']),
      ativo: _booleano(map['ativo']),
      autoConfirmar: _booleano(map['auto_confirmar']),
      ultimoPoll: _textoNulo(map['ultimo_poll']),
      ultimoErro: _textoNulo(map['ultimo_erro']),
      pedidos: pedidosBrutos.map(
        (chave, valor) => MapEntry(chave, (valor as num?)?.toInt() ?? 0),
      ),
    );
  }
}

/// Resposta de `/api/ifood/status`.
class IfoodStatus {
  final bool ok;
  final bool mock;
  final bool pollerAtivo;
  final List<IfoodIntegracaoStatus> integracoes;

  const IfoodStatus({
    this.ok = false,
    this.mock = false,
    this.pollerAtivo = false,
    this.integracoes = const [],
  });

  factory IfoodStatus.fromMap(Map<String, dynamic> map) {
    return IfoodStatus(
      ok: _booleano(map['ok']),
      mock: _booleano(map['mock']),
      pollerAtivo: _booleano(map['poller_ativo']),
      integracoes: _listaDeMapas(map['integracoes'])
          .map(IfoodIntegracaoStatus.fromMap)
          .toList(),
    );
  }
}

/// Resposta de `/health` do backend.
class IfoodHealth {
  final bool ok;
  final String versao;
  final bool mock;
  final int integracoesAtivas;
  final bool pollerAtivo;
  final String? ultimoPoll;
  final String? ultimoErro;

  const IfoodHealth({
    this.ok = false,
    this.versao = '',
    this.mock = false,
    this.integracoesAtivas = 0,
    this.pollerAtivo = false,
    this.ultimoPoll,
    this.ultimoErro,
  });

  factory IfoodHealth.fromMap(Map<String, dynamic> map) {
    return IfoodHealth(
      ok: _booleano(map['ok']),
      versao: _texto(map['versao']),
      mock: _booleano(map['mock']),
      integracoesAtivas: (map['integracoes_ativas'] as num?)?.toInt() ?? 0,
      pollerAtivo: _booleano(map['poller_ativo']),
      ultimoPoll: _textoNulo(map['ultimo_poll']),
      ultimoErro: _textoNulo(map['ultimo_erro']),
    );
  }
}
