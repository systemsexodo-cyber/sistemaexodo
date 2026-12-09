import 'package:flutter_test/flutter_test.dart';
import 'package:sistema_exodo_novo/models/forma_pagamento.dart';
import 'package:sistema_exodo_novo/models/ifood_pedido.dart';
import 'package:sistema_exodo_novo/services/ifood_service.dart';

Map<String, dynamic> _pedidoExemplo() {
  return {
    'order_id': 'abc-123',
    'empresa_id': 'default',
    'merchant_id': 'merchant-1',
    'display_id': '1042',
    'situacao': 'confirmado',
    'status_sugerido': 'Em Andamento',
    'importado': false,
    'criado_em': '2026-12-07T18:00:00Z',
    'atualizado_em': '2026-12-07T18:05:00Z',
    'pedido': {
      'order_id': 'abc-123',
      'display_id': '1042',
      'empresa_id': 'default',
      'merchant_id': 'merchant-1',
      'situacao': 'confirmado',
      'status_sugerido': 'Em Andamento',
      'criado_em': '2026-12-07T18:00:00Z',
      'tipo': 'DELIVERY',
      'canal': 'IFOOD',
      'cliente': {
        'id': 'cliente-1',
        'nome': 'Maria Silva',
        'telefone': '11999998888',
        'documento': '123.456.789-00',
      },
      'endereco': {
        'formatado': 'Rua A, 10 - Centro, São Paulo/SP',
        'logradouro': 'Rua A',
        'numero': '10',
        'complemento': 'Apto 12',
        'bairro': 'Centro',
        'cidade': 'São Paulo',
        'uf': 'SP',
        'cep': '01000-000',
      },
      'entrega': {
        'modo': 'DELIVERY',
        'previsao': '2026-12-07T19:00:00Z',
        'codigo_retirada': null,
        'entregue_por': null,
      },
      'itens': [
        {
          'id': 'item-1',
          'nome': 'Ração Premium',
          'quantidade': 2,
          'preco_unitario': 25.0,
          'preco_total': 54.0,
          'observacoes': 'Sem cebola',
          'adicionais': [
            {
              'id': 'adicional-1',
              'nome': 'Extra',
              'quantidade': 1,
              'preco': 4.0,
            },
          ],
        },
      ],
      'pagamentos': {
        'prepago': 0.0,
        'pendente': 58.0,
        'metodos': [
          {
            'metodo': 'CASH',
            'tipo': 'CASH',
            'valor': 58.0,
            'bandeira': null,
            'troco_para': 100.0,
            'prepago': false,
          },
        ],
      },
      'totais': {
        'subtotal': 54.0,
        'taxa_entrega': 8.0,
        'desconto': 4.0,
        'total': 58.0,
      },
      'observacoes': 'Entregar na portaria',
    },
  };
}

void main() {
  test('lê o resumo do backend e converte para Pedido local', () {
    final ifood = IfoodPedido.fromMap(_pedidoExemplo());

    expect(ifood.orderId, 'abc-123');
    expect(ifood.displayId, '1042');
    expect(ifood.situacao, 'confirmado');
    expect(ifood.situacaoExibicao, 'Confirmado');
    expect(ifood.cliente.nome, 'Maria Silva');
    expect(ifood.endereco?.linhaUnica, 'Rua A, 10 - Centro, São Paulo/SP');
    expect(ifood.itens.single.precoUnitarioEfetivo, 27.0);
    expect(ifood.totalEfetivo, 58.0);

    final pedido = ifood.paraPedido(numero: 'PED-0007');

    expect(pedido.numero, 'PED-0007');
    expect(pedido.origem, 'iFood');
    expect(pedido.origemEcommerce, isFalse);
    expect(pedido.status, 'Em Andamento');
    expect(pedido.senha, '1042');
    expect(pedido.clienteNome, 'Maria Silva');
    expect(pedido.clienteTelefone, '11999998888');
    expect(pedido.produtos.single.preco, 27.0);
    expect(pedido.produtos.single.quantidade, 2);
    expect(pedido.produtos.single.adicionais.single.nome, 'Extra');
    expect(pedido.deliveryInfo?.status, 'Em Preparo');
    expect(pedido.deliveryInfo?.taxaEntrega, 8.0);

    // O total do pedido local precisa reproduzir exatamente o total do iFood.
    expect(pedido.totalGeral, closeTo(58.0, 0.001));

    final pagamento = pedido.pagamentos.single;
    expect(pagamento.tipo, TipoPagamento.dinheiro);
    expect(pagamento.valor, 58.0);
    expect(pagamento.valorRecebido, 100.0);
    expect(pagamento.troco, closeTo(42.0, 0.001));
    expect(pagamento.recebido, isFalse);

    // A importação é idempotente: o mesmo pedido gera sempre o mesmo id.
    expect(
      ifood.paraPedido(numero: 'PED-0008').id,
      ifood.paraPedido(numero: 'PED-0007').id,
    );
  });

  test('sem métodos de pagamento cria um lançamento pendente', () {
    final dados = _pedidoExemplo();
    final normalizado = Map<String, dynamic>.from(dados['pedido'] as Map);
    normalizado['pagamentos'] = {'prepago': 0, 'pendente': 58.0, 'metodos': []};
    dados['pedido'] = normalizado;

    final pedido = IfoodPedido.fromMap(dados).paraPedido(numero: 'PED-0009');

    expect(pedido.pagamentos.single.tipo, TipoPagamento.outro);
    expect(pedido.pagamentos.single.nomeForma, 'iFood');
    expect(pedido.pagamentos.single.valor, 58.0);
    expect(pedido.pagamentos.single.recebido, isFalse);
  });

  test('normaliza a URL do backend e monta o endpoint da API', () {
    const padrao = IfoodConfig(
      baseUrl: 'http://127.0.0.1:8107/',
      apiKey: 'dev-key',
    );
    expect(padrao.urlApi, 'http://127.0.0.1:8107/api/ifood');

    const semEsquema = IfoodConfig(
      baseUrl: 'localhost:8107/api/ifood',
      apiKey: 'dev-key',
    );
    expect(semEsquema.urlApi, 'http://localhost:8107/api/ifood');

    const vazia = IfoodConfig();
    expect(vazia.configurado, isFalse);
    expect(const IfoodConfig(baseUrl: 'http://x', apiKey: 'k').configurado, isTrue);
  });
}
