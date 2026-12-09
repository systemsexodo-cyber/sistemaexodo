import 'package:flutter/material.dart';

/// Central de integrações com aplicativos e marketplaces.
///
/// Por enquanto o iFood aparece como "Em breve": a integração ainda não está
/// liberada para uso, então o cartão fica desabilitado e apenas informa que
/// estará disponível futuramente.
class IntegracoesPage extends StatelessWidget {
  const IntegracoesPage({super.key});

  static const Color _fundo = Color(0xFF12121A);
  static const Color _painel = Color(0xFF1B1B26);
  static const Color _borda = Color(0xFF2C2C3A);
  static const Color _ifood = Color(0xFFEA1D2C);

  void _mostrarEmBreve(BuildContext context, String nome) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('A integração com o $nome estará disponível em breve.'),
        backgroundColor: const Color(0xFF1B1B26),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _fundo,
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E1E2E),
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('Integrações'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Conecte o Êxodo aos seus aplicativos',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Receba pedidos dos marketplaces direto no sistema.',
                  style: TextStyle(color: Colors.white54, fontSize: 13),
                ),
                const SizedBox(height: 24),
                const Text(
                  'MARKETPLACES',
                  style: TextStyle(
                    color: Colors.white38,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 12),
                _construirCartao(
                  context,
                  nome: 'iFood',
                  descricao: 'Receba os pedidos do iFood direto na Central de Pedidos.',
                  cor: _ifood,
                  icone: Icons.delivery_dining,
                ),
                const SizedBox(height: 24),
                Row(
                  children: const [
                    Icon(Icons.hourglass_empty, color: Colors.white38, size: 16),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Mais integrações chegam em breve.',
                        style: TextStyle(color: Colors.white38, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Cartão de uma integração. Como o iFood ainda está em desenvolvimento,
  /// ele é exibido com o selo "Em breve" e sem ação de conexão.
  Widget _construirCartao(
    BuildContext context, {
    required String nome,
    required String descricao,
    required Color cor,
    required IconData icone,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _painel,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _borda),
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: cor.withOpacity(0.15),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icone, color: cor, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      nome,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.amber.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.amber.withOpacity(0.4),
                        ),
                      ),
                      child: const Text(
                        'Em breve',
                        style: TextStyle(
                          color: Colors.amber,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  descricao,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Em breve',
            onPressed: () => _mostrarEmBreve(context, nome),
            icon: const Icon(Icons.lock_outline, color: Colors.white24),
          ),
        ],
      ),
    );
  }
}
