import 'historico_mensalidade.dart';

/// Chaves de cobrança da empresa em `configuracoes`.
///
/// Elas são gravadas por vários computadores (e pelo portal) dentro do MESMO
/// blob `configuracoes`. Sem proteção, um PC que ainda tem a cópia antiga
/// reenvia `ultimo_mes_pago` velho para a nuvem e desfaz o OK/Pix dado em outro
/// PC: aí todas as máquinas da loja voltam a pedir o pagamento.
class ConfigMensalidade {
  const ConfigMensalidade._();

  /// Chaves que representam o pagamento. `historico_pagamentos` e `bloqueado`
  /// têm tratamento próprio (união e portal manda, respectivamente).
  static const List<String> chaves = [
    'ultimo_mes_pago',
    'status_pagamento',
    'data_cobranca',
    'data_inicio',
    'valor_mensalidade',
    'mercado_pago_payment_id',
    'mercado_pago_pago_em',
  ];

  /// Devolve as configurações a gravar mantendo o pagamento mais novo.
  ///
  /// Vence o lado com `ultimo_mes_pago` maior (formato `AAAA-MM`); no empate
  /// fica o local, que é a escrita em andamento. O histórico dos dois lados é
  /// unido para nenhum pagamento registrado se perder, e um bloqueio manual
  /// feito no portal (`bloqueado`) nunca é desfeito por uma cópia velha.
  static Map<String, dynamic> proteger({
    required Map<String, dynamic> local,
    required Map<String, dynamic> nuvem,
  }) {
    final mesLocal = (local['ultimo_mes_pago'] ?? '').toString().trim();
    final mesNuvem = (nuvem['ultimo_mes_pago'] ?? '').toString().trim();
    final nuvemVence = mesNuvem.compareTo(mesLocal) > 0;

    final vencedor = nuvemVence ? nuvem : local;
    final perdedor = nuvemVence ? local : nuvem;

    final mesclado = Map<String, dynamic>.from(local);
    for (final chave in chaves) {
      final valor = vencedor[chave];
      if (valor != null) {
        mesclado[chave] = valor;
      } else if (perdedor[chave] != null) {
        mesclado[chave] = perdedor[chave];
      }
    }

    final historico = HistoricoMensalidade.mesclar(
      HistoricoMensalidade.ler(local),
      HistoricoMensalidade.ler(nuvem),
    );
    if (historico.isNotEmpty) {
      mesclado[HistoricoMensalidade.chave] = historico;
    }

    final bloqueadoNuvem = nuvem['bloqueado'];
    // Bloqueado decidido pelo vencedor, mas se a nuvem tiver bloqueio manual,
    // ele sempre prevalece.
    mesclado['bloqueado'] = vencedor['bloqueado'];
    if (bloqueadoNuvem == true || bloqueadoNuvem == 'true') {
      mesclado['bloqueado'] = true;
    }

    return mesclado;
  }
}
