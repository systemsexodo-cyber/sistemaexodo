import '../models/cliente.dart';
import '../models/endereco_cliente.dart';
import '../models/pedido.dart';

/// Resolve o endereço completo do cliente a partir de um endereço que pode ter
/// vindo cortado do cadastro.
///
/// Cadastros antigos (importados) guardam só o começo do logradouro
/// ("Rua Parintins..") no campo `endereco`, e esse texto acabou copiado para o
/// pedido. A lista `enderecos` do cliente normalmente tem o endereço inteiro,
/// então ela é usada para completar o que aparece no card e nas impressões.
class EnderecoPedido {
  EnderecoPedido._();

  /// Clientes carregados pelo `DataService`. As impressões recebem apenas o
  /// `Pedido`, então a lista é registrada aqui para elas poderem completar o
  /// endereço sem consultar banco.
  static List<Cliente> _clientes = const [];

  /// Chamado pelo `DataService` ao carregar/sincronizar clientes.
  static void usarClientes(List<Cliente> clientes) => _clientes = clientes;

  static String _limpar(String valor) =>
      valor.trim().replaceFirst(RegExp(r'[\s.,;:-]+$'), '');

  static bool _comecaCom(String texto, String prefixo) =>
      texto.toLowerCase().startsWith(prefixo.toLowerCase());

  static EnderecoCliente? _enderecoCadastrado(Cliente? cliente) {
    if (cliente == null || cliente.enderecos.isEmpty) return null;
    final padrao = cliente.enderecos.firstWhere(
      (e) => e.isDefault,
      orElse: () => cliente.enderecos.first,
    );
    if (padrao.logradouro.trim().isEmpty) return null;
    return padrao;
  }

  /// Localiza o cliente dono do pedido na lista carregada.
  static Cliente? clienteDoPedido(Pedido pedido) {
    if (_clientes.isEmpty) return null;

    final id = pedido.clienteId;
    if (id != null && id.isNotEmpty) {
      for (final cliente in _clientes) {
        if (cliente.id == id) return cliente;
      }
    }

    final nome = (pedido.clienteNome ?? '').trim().toLowerCase();
    if (nome.isEmpty) return null;
    final telefone = (pedido.clienteTelefone ?? '').replaceAll(
      RegExp(r'[^0-9]'),
      '',
    );

    for (final cliente in _clientes) {
      if (cliente.nome.trim().toLowerCase() != nome) continue;
      if (telefone.isEmpty) return cliente;
      final telCliente = [cliente.telefone, cliente.telefone2, cliente.whatsapp]
          .whereType<String>()
          .map((t) => t.replaceAll(RegExp(r'[^0-9]'), ''))
          .any((t) => t.isNotEmpty && t == telefone);
      if (telCliente) return cliente;
    }
    return null;
  }

  /// Pedido de retirada na loja: o texto guardado é o endereço da loja, não o
  /// endereço do cliente — misturar os dois confunde quem lê a impressão.
  static bool ehRetirada(String? endereco) {
    final texto = _limpar(endereco ?? '').toLowerCase();
    return texto.startsWith('retirada') || texto.startsWith('cliente busca');
  }

  /// Endereço completo do cliente dono do pedido (cadastro), sem o corte do
  /// campo `endereco` antigo ("Rua Parintins..").
  static String? enderecoDoCliente(Pedido pedido) {
    final cliente = clienteDoPedido(pedido);
    if (cliente == null) return null;
    final cadastrado = _enderecoCadastrado(cliente);
    if (cadastrado != null) return _limpar(cadastrado.enderecoCompleto);
    final completo = cliente.enderecoCompleto.trim();
    if (completo.isEmpty || completo == 'Endereço não informado') return null;
    return _limpar(completo);
  }

  /// Monta o endereço exibido/impresso: parte do endereço do pedido e completa
  /// com número, complemento, bairro e cidade do cadastro do cliente quando
  /// ainda não estiverem no texto.
  static String? montar(String? enderecoBase, Cliente? cliente) {
    final base = _limpar(enderecoBase ?? '');
    // Retirada na loja: devolve o texto como veio, sem os dados do cliente.
    if (ehRetirada(base)) return base;
    final cadastrado = _enderecoCadastrado(cliente);

    if (cadastrado != null) {
      final logradouro = cadastrado.logradouro.trim();
      final mesmoEndereco =
          base.isEmpty ||
          _comecaCom(logradouro, base) ||
          _comecaCom(base, logradouro);
      // Um número explícito na base precisa bater com o do cadastro, senão o
      // endereço é outro (entrega em local diferente do endereço principal).
      final numeroCadastro = cadastrado.numero.trim();
      final numeroBase = RegExp(r'\d+').firstMatch(base)?.group(0);
      final numeroBate =
          numeroCadastro.isEmpty ||
          numeroBase == null ||
          numeroBase == numeroCadastro;
      if (mesmoEndereco && numeroBate) {
        return _limpar(cadastrado.enderecoCompleto);
      }
    }

    if (base.isEmpty) {
      if (cliente == null) return null;
      final completo = cliente.enderecoCompleto.trim();
      return completo == 'Endereço não informado' ? null : _limpar(completo);
    }
    if (cliente == null) return base;

    final partes = <String>[base];
    final cidade = (cliente.cidade ?? '').trim();
    final estado = (cliente.estado ?? '').trim();
    final extras = <String>[
      _limpar(cliente.numero ?? ''),
      _limpar(cliente.complemento ?? ''),
      _limpar(cliente.bairro ?? ''),
      cidade.isEmpty ? '' : (estado.isEmpty ? cidade : '$cidade - $estado'),
    ];
    for (final extra in extras) {
      if (extra.isEmpty) continue;
      final jaContido = partes.any(
        (p) => p.toLowerCase().contains(extra.toLowerCase()),
      );
      if (!jaContido) partes.add(extra);
    }
    return partes.join(', ');
  }

  /// Devolve o logradouro sem o corte do cadastro antigo ("Rua Parintins..").
  /// Usado nas caixas de entrega que imprimem bairro/cidade/CEP em linhas
  /// separadas e só precisam do nome completo da rua.
  static String? logradouroCompleto(String? logradouro, Cliente? cliente) {
    final base = _limpar(logradouro ?? '');
    final cadastrado = _enderecoCadastrado(cliente);
    if (cadastrado != null) {
      final completo = cadastrado.logradouro.trim();
      if (base.isEmpty || _comecaCom(completo, base) || _comecaCom(base, completo)) {
        return completo;
      }
    }
    return base.isEmpty ? null : base;
  }

  /// Cópia do pedido com o `clienteEndereco` completo (quando dá para completar).
  static Pedido completar(Pedido pedido) {
    final completo = montar(pedido.clienteEndereco, clienteDoPedido(pedido));
    if (completo == null || completo.isEmpty) return pedido;
    if (completo == pedido.clienteEndereco) return pedido;
    return pedido.copyWith(clienteEndereco: completo);
  }
}
