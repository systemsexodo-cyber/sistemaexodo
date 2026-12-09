// O mês pago não pode andar para trás quando vários PCs sincronizam.
//
// Cada computador da loja guarda a própria cópia de `configuracoes` e sobe o
// blob inteiro. Antes, um PC com `ultimo_mes_pago` velho apagava na nuvem o
// OK/Pix dado em outro PC — e todas as máquinas voltavam a pedir pagamento
// ("tenho que dar OK em pagamento em todos os PC"). Estes testes travam a
// regra usada em todo upsert de `empresas`.
//
// Rodar: flutter test test/config_mensalidade_protecao_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:sistema_exodo_novo/services/config_mensalidade.dart';

void main() {
  test('cópia velha de um PC não desfaz o mês já pago na nuvem', () {
    final mesclado = ConfigMensalidade.proteger(
      local: {
        'ultimo_mes_pago': '2026-11',
        'status_pagamento': 'inadimplente',
        'bloqueado': true,
        'data_cobranca': '2026-07-05',
      },
      nuvem: {
        'ultimo_mes_pago': '2026-12',
        'status_pagamento': 'pago',
        'bloqueado': false,
        'data_cobranca': '2026-07-05',
        'mercado_pago_payment_id': '123',
      },
    );

    expect(mesclado['ultimo_mes_pago'], '2026-12');
    expect(mesclado['status_pagamento'], 'pago');
    expect(mesclado['bloqueado'], false);
    expect(mesclado['mercado_pago_payment_id'], '123');
  });

  test('o OK feito agora neste PC (mês mais novo) continua subindo', () {
    final mesclado = ConfigMensalidade.proteger(
      local: {'ultimo_mes_pago': '2027-01', 'status_pagamento': 'pago'},
      nuvem: {'ultimo_mes_pago': '2026-12', 'status_pagamento': 'pago'},
    );

    expect(mesclado['ultimo_mes_pago'], '2027-01');
    expect(mesclado['status_pagamento'], 'pago');
  });

  test('histórico dos dois lados é unido sem perder pagamento', () {
    final mesclado = ConfigMensalidade.proteger(
      local: {
        'ultimo_mes_pago': '2026-11',
        'historico_pagamentos': [
          {
            'competencia': '2026-11',
            'pago_em': '2026-11-05T10:00:00.000Z',
            'origem': 'manual',
          },
        ],
      },
      nuvem: {
        'ultimo_mes_pago': '2026-12',
        'historico_pagamentos': [
          {
            'competencia': '2026-12',
            'pagamento_id': '999',
            'pago_em': '2026-12-04T10:00:00.000Z',
            'origem': 'mercado_pago',
          },
        ],
      },
    );

    final historico = mesclado['historico_pagamentos'] as List;
    expect(historico.length, 2);
    expect(
      historico.map((r) => (r as Map)['competencia']).toList(),
      ['2026-11', '2026-12'],
    );
    expect(mesclado['ultimo_mes_pago'], '2026-12');
  });

  test('bloqueio manual do portal não é desfeito por cópia velha de PC', () {
    final mesclado = ConfigMensalidade.proteger(
      local: {
        'ultimo_mes_pago': '2026-12',
        'bloqueado': false,
        'valor_mensalidade': 120.0,
      },
      nuvem: {'ultimo_mes_pago': '2026-12', 'bloqueado': true},
    );

    expect(mesclado['bloqueado'], true);
    // O que só existe de um lado continua lá.
    expect(mesclado['valor_mensalidade'], 120.0);
  });

  test('configurações sem mensalidade passam intactas', () {
    final mesclado = ConfigMensalidade.proteger(
      local: {'ecommerce': {'tema': 'escuro'}, 'estoques': []},
      nuvem: {'ecommerce': {'tema': 'claro'}},
    );

    expect(mesclado['ecommerce'], {'tema': 'escuro'});
    expect(mesclado['estoques'], []);
    expect(mesclado.containsKey('ultimo_mes_pago'), isFalse);
  });
}
