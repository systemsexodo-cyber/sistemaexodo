/// Como os itens saem nas impressões (cupom não fiscal, comprovante de pedido,
/// DANFE da NFC-e, comanda).
///
/// Lançamentos "Diversos" do PDV são gravados como o prefixo "Diversos" + a
/// descrição digitada e com código `DIV-xxxx` / `9999` só para agrupar e
/// identificar a linha no carrinho.
/// No papel isso é ruído: o cupom sai apenas com a descrição que o operador
/// digitou ("Diversos teste" → "teste").
class ItemImpressao {
  ItemImpressao._();

  /// O item é um lançamento "Diversos"? Reconhece pelo código gerado pelo
  /// sistema (`DIV-xxxx`, `9999`, `COD-9999`) ou pelo prefixo da descrição.
  static bool ehDiversos({String? codigo, required String descricao}) {
    final cod = (codigo ?? '').trim();
    final codUpper = cod.toUpperCase();
    if (codUpper.startsWith('DIV-')) return true;
    if (cod == '9999' || codUpper == 'COD-9999') return true;
    return descricao.toLowerCase().trim().startsWith('diversos');
  }

  /// Remove o prefixo "Diversos" (e separadores como `:` ou `-`) do começo da
  /// descrição. Se a descrição for só "Diversos", mantém a palavra para a linha
  /// não ficar vazia.
  static String semPrefixoDiversos(String descricao) {
    final limpa = descricao
        .replaceFirst(
          RegExp(r'^\s*diversos\b[:\-\s]*', caseSensitive: false),
          '',
        )
        .trim();
    return limpa.isEmpty ? descricao : limpa;
  }

  /// Texto do item na impressão.
  ///
  /// [incluirCodigo] mantém o código na frente da descrição (DANFE); itens
  /// "Diversos" nunca mostram o código, que só existe para o sistema.
  static String descricao(
    String descricao, {
    String? codigo,
    bool incluirCodigo = false,
  }) {
    final ehDiv = ehDiversos(codigo: codigo, descricao: descricao);
    final texto = ehDiv ? semPrefixoDiversos(descricao) : descricao;
    final cod = (codigo ?? '').trim();
    if (incluirCodigo && !ehDiv && cod.isNotEmpty) return '$cod $texto';
    return texto;
  }
}
