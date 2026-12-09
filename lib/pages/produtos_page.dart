import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:flutter/services.dart';
import '../models/produto.dart';
import '../models/perfil_tributario.dart';
import '../services/data_service.dart';
import '../services/auth_service.dart';
import '../services/permission_service.dart';
import '../produto_form.dart' as produto_form;
import '../services/excel_export_service.dart';
import '../custom_app_bar.dart';
import '../theme.dart';
import '../widgets/permission_widget.dart';
import '../models/permissao.dart';
import '../utils/busca_produtos.dart';
import 'ajuste_estoque_massa_page.dart';
import 'entrada_rapida_produtos_page.dart';
import 'estoque_relatorio_geral_page.dart';
import 'estoque_reposicao_page.dart';
import 'quebras_page.dart';
import 'consumo_interno_page.dart';
import 'inventario_page.dart';
import '../services/inventario_print_service.dart';
import 'producao_page.dart';
import 'editor_etiqueta_page.dart';

class ProdutosPage extends StatefulWidget {
  const ProdutosPage({super.key});

  @override
  State<ProdutosPage> createState() => _ProdutosPageState();
}

enum SortOption { codigo, nome, recentes, grupo, unidade }

class _ProdutosPageState extends State<ProdutosPage> {
  String _busca = '';
  final _buscaController = TextEditingController();
  // O próprio nó do campo de busca trata as setas: o TextField consome
  // ArrowUp/ArrowDown e nenhum Focus ancestral recebia o evento.
  late final FocusNode _buscaFocusNode =
      FocusNode(onKeyEvent: _handleBuscaKey);
  List<Produto> _produtosVisiveis = const [];
  final Map<int, GlobalKey> _itemKeys = {};
  SortOption _sortOption = SortOption.codigo;
  int _selectedIndex = -1; // Índice para navegação por teclado

  // Para edição rápida
  String? _editandoId;
  final _precoController = TextEditingController();
  final _estoqueController = TextEditingController();

  // Filtro de estoque e grupo
  int? _filtroEstoque; // null = todos, 10, 20, 30
  String? _filtroGrupo; 
  String? _filtroUnidade; // Novo: Filtro por unidade (UN, KG, etc)
  bool? _filtroAtivo; // null = todos, true = ativos, false = desativados

  // Seleção para edição em massa
  final Set<String> _selecionados = {};
  bool _modoSelecao = false;

  // ==================== PAGINAÇÃO INTELIGENTE ====================
  static const int _itensPorPagina = 50; // Aumentado para 50 para reduzir rebuilds ao rolar
  int _itensVisiveis = 200; // Aumentado de 50 para 200 para carregar um catálogo maior inicialmente
  final ScrollController _scrollController = ScrollController();
  bool _carregando = false;
  final NumberFormat _formatoMoeda = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
  
  // Cache de resultados filtrados para performance
  List<Produto> _cacheFiltrados = [];
  String _cacheBusca = "";
  int? _cacheEstoque;
  String? _cacheGrupo;
  String? _cacheUnidade;
  bool? _cacheAtivo;
  SortOption _cacheSort = SortOption.codigo;
  int _cacheTotalService = 0;
  // Hash baseado no updatedAt do produto mais recente — invalida cache após qualquer edição
  int _cacheUpdateHash = 0;


  bool _podeVerCusto(BuildContext context) {
    final authService = Provider.of<AuthService>(context, listen: false);
    final usuario = authService.usuarioAtual;
    if (usuario == null) return false;
    if (usuario.isAdmin || usuario.isGerente || usuario.isMaster || usuario.email.toLowerCase() == 'user') {
      return true;
    }
    final permissionService = PermissionService();
    return permissionService.temPermissao(usuario, TipoPermissao.produtosVisualizarCusto) ||
           permissionService.temPermissao(usuario, TipoPermissao.vendasVerCusto);
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _buscaFocusNode.dispose();
    _buscaController.dispose();
    _precoController.dispose();
    _estoqueController.dispose();
    super.dispose();
  }

  // Lazy loading - carrega mais quando chega perto do fim
  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _carregarMais();
    }
  }

  void _carregarMais() {
    if (!_carregando) {
      setState(() {
        _carregando = true;
      });

      // Simula um pequeno delay para não travar a UI
      Future.delayed(const Duration(milliseconds: 100), () {
        if (mounted) {
          setState(() {
            _itensVisiveis += _itensPorPagina;
            _carregando = false;
          });
        }
      });
    }
  }

  // Reset paginação quando busca/filtro muda
  void _resetPaginacao() {
    _itensVisiveis = _itensPorPagina;
    _selectedIndex = -1; // Reseta seleção ao filtrar
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  void _scrollToSelectedIndex() {
    if (_selectedIndex < 0) return;

    // Usa a posição real do item: as linhas variam de altura (selos, lote).
    final ctx = _itemKeys[_selectedIndex]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutQuart,
      );
      return;
    }

    if (!_scrollController.hasClients) return;
    // Fallback para item ainda não construído (fora do cache do ListView).
    const double itemHeight = 80.0;
    final scrollPosition = _selectedIndex * itemHeight;
    final viewportHeight = _scrollController.position.viewportDimension;
    final targetScroll =
        (scrollPosition - (viewportHeight / 2) + (itemHeight / 2))
            .clamp(0.0, _scrollController.position.maxScrollExtent);
    _scrollController.animateTo(
      targetScroll,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutQuart,
    );
  }

  /// Setas no campo de busca: descem/sobem a seleção da lista.
  KeyEventResult _handleBuscaKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final tecla = event.logicalKey;
    if (tecla == LogicalKeyboardKey.arrowDown) {
      _moverSelecao(1);
      return KeyEventResult.handled;
    }
    if (tecla == LogicalKeyboardKey.arrowUp) {
      _moverSelecao(-1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _moverSelecao(int delta) {
    final total = _produtosVisiveis.length;
    if (total == 0) return;
    setState(() {
      var novo = _selectedIndex + delta;
      if (novo < -1) novo = -1;
      if (novo > total - 1) novo = total - 1;
      _selectedIndex = novo;
      // Lazy loading antecipado via teclado
      if (delta > 0 && _selectedIndex >= _itensVisiveis - 5) {
        _itensVisiveis += _itensPorPagina;
      }
    });
    _scrollToSelectedIndex();
  }

  void _iniciarEdicaoRapida(Produto produto) {
    setState(() {
      _editandoId = produto.id;
      _precoController.text = produto.preco.toStringAsFixed(2);
      _estoqueController.text = produto.estoque.toString();
    });
  }

  void _salvarEdicaoRapida(Produto produto) {
    final service = Provider.of<DataService>(context, listen: false);

    final novoPreco =
        double.tryParse(_precoController.text.replaceAll(',', '.')) ??
        produto.preco;
    final novoEstoque =
        double.tryParse(_estoqueController.text.replaceAll(',', '.')) ?? produto.estoque;

    // Usar copyWith para preservar TODOS os campos, incluindo e-commerce
    final produtoAtualizado = produto.copyWith(
      preco: novoPreco,
      estoque: novoEstoque,
      updatedAt: DateTime.now(),
    );

    service.updateProduto(produtoAtualizado);

    setState(() {
      _editandoId = null;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('✅ ${produto.nome} atualizado!'),
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 1),
      ),
    );
  }

  void _cancelarEdicao() {
    setState(() {
      _editandoId = null;
    });
  }

  Future<void> _gerarInventario(
      {required bool isRetroativo, DateTime? dataAlvo}) async {
    final service = Provider.of<DataService>(context, listen: false);
    try {
      debugPrint('>>> [ProdutosPage] Gerando inventário (Retroativo: $isRetroativo)...');
      
      // Pegar todos os produtos para garantir o inventário completo
      final todosProdutos = service.produtos;
      
      if (todosProdutos.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nenhum produto cadastrado para o inventário')),
        );
        return;
      }

      final String? caminho;
      if (isRetroativo && dataAlvo != null) {
        // Enviar os produtos e o histórico completo para a reconstrução lógica
        caminho = await ExcelExportService.exportarInventarioRetroativo(
            todosProdutos, service.estoqueHistorico, dataAlvo);
      } else {
        // Inventário atual (apenas produtos ativos com estoque > 0)
        final ativos = todosProdutos.where((p) => p.estoque > 0).toList();
        caminho = await ExcelExportService.exportarInventarioContabilidade(ativos);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('✓ Inventário ${isRetroativo ? "Retroativo" : "Atual"} salvo em:\n${caminho ?? "downloads"}'),
          backgroundColor: isRetroativo ? Colors.amber.shade800 : Colors.amber,
          duration: const Duration(seconds: 6),
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('❌ Erro no inventário: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }
  
  void _copiarDescricao(Produto produto) {
    final texto = [
      'Produto: ${produto.nome}',
      if (produto.descricao != null && produto.descricao!.isNotEmpty) 'Descrição: ${produto.descricao}',
      'Preço: ${NumberFormat.currency(locale: "pt_BR", symbol: "R\$").format(produto.precoAtual)}',
      if (produto.codigo != null && produto.codigo!.isNotEmpty) 'Código: ${produto.codigo}',
      if (produto.todosCodigosBarras.isNotEmpty) 'Barras: ${produto.todosCodigosBarras.join(', ')}',
    ].join('\n');
    
    Clipboard.setData(ClipboardData(text: texto));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('✅ Informações copiadas para a área de transferência!'),
        backgroundColor: Colors.blueAccent,
        duration: Duration(seconds: 2),
      )
    );
  }

  void _clonarProduto(Produto produto) {
    // Criar um clone com ID vazio para que o DataService gere um novo
    final clone = produto.copyWith(
      id: '', 
      codigo: '', // Importante para que o Form saiba que deve gerar o PRÓXIMO disponível
      nome: '${produto.nome} (Cópia)',
      estoque: 0,
      updatedAt: DateTime.now(),
      createdAt: DateTime.now(),
    );
    
    // Abrir o formulário com o clone, marcando como clone para usar addProduto no onSave
    _showForm(context, produto: clone, isClone: true);
  }

  void _toggleAtivoProduto(Produto produto) async {
    final service = Provider.of<DataService>(context, listen: false);
    final novoStatus = !produto.ativo;
    final produtoAtualizado = produto.copyWith(
      ativo: novoStatus,
      updatedAt: DateTime.now(),
    );
    await service.updateProduto(produtoAtualizado);
    setState(() {});
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(novoStatus
              ? '✅ ${produto.nome} foi ATIVADO no PDV!'
              : '🚫 ${produto.nome} foi DESATIVADO no PDV!'),
          backgroundColor: novoStatus ? Colors.green : Colors.orange,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  /// Abre diálogo de opções e imprime o inventário para contagem física.
  void _imprimirInventarioContagem(BuildContext context, DataService service, List<Produto> produtos) async {
    if (produtos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nenhum produto para imprimir')),
      );
      return;
    }

    final empresa = service.empresaAtual;
    if (empresa == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Empresa não configurada')),
      );
      return;
    }

    // Obter grupos dos produtos filtrados
    final grupos = produtos.map((p) => p.grupo).where((g) => g.isNotEmpty).toSet().toList()..sort();
    String? grupoSelecionado;
    bool mostrarEstoque = true;

    final resultado = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E2E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Row(
            children: [
              Icon(Icons.print, color: Colors.white, size: 24),
              SizedBox(width: 10),
              Text('Imprimir Inventário', style: TextStyle(color: Colors.white, fontSize: 18)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Gerar lista de ${produtos.length} produto(s) para contagem física.',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 16),
              // Filtro de grupo
              if (grupos.length > 1) ...[
                const Text('Grupo:', style: TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String?>(
                      value: grupoSelecionado,
                      isExpanded: true,
                      dropdownColor: const Color(0xFF2A2D3E),
                      icon: const Icon(Icons.keyboard_arrow_down, color: Colors.blueAccent),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      hint: const Text('Todos os grupos', style: TextStyle(color: Colors.white54)),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Todos os grupos'),
                        ),
                        ...grupos.map((g) => DropdownMenuItem(
                          value: g,
                          child: Text(g),
                        )),
                      ],
                      onChanged: (v) => setDialogState(() => grupoSelecionado = v),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              // Opção de mostrar estoque
              Container(
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.03),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: CheckboxListTile(
                  title: const Text('Mostrar estoque do sistema', style: TextStyle(color: Colors.white, fontSize: 13)),
                  subtitle: const Text('Útil para conferência. Desmarque para lista em branco.', style: TextStyle(color: Colors.white54, fontSize: 11)),
                  value: mostrarEstoque,
                  activeColor: Colors.blueAccent,
                  dense: true,
                  onChanged: (v) => setDialogState(() => mostrarEstoque = v ?? true),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('CANCELAR', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.print, size: 18),
              onPressed: () => Navigator.pop(context, {
                'grupo': grupoSelecionado,
                'mostrarEstoque': mostrarEstoque,
              }),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent),
              label: const Text('IMPRIMIR'),
            ),
          ],
        ),
      ),
    );

    if (resultado == null) return;

    // Filtrar por grupo se necessário
    var produtosImprimir = produtos;
    if (resultado['grupo'] != null) {
      produtosImprimir = produtos.where((p) => p.grupo == resultado['grupo']).toList();
    }

    try {
      await InventarioPrintService.imprimirInventario(
        produtos: produtosImprimir,
        empresa: empresa,
        context: context,
        filtroGrupo: resultado['grupo'],
        mostrarEstoque: resultado['mostrarEstoque'] ?? true,
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('❌ Erro ao imprimir: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  void _exportarCsv(List<Produto> produtos) {
    try {
      debugPrint('>>> [ProdutosPage] Iniciando exportação CSV...');
      if (produtos.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nenhum produto filtrado para exportar')),
        );
        return;
      }
      ExcelExportService.exportarProdutosCSV(produtos);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✓ CSV exportado! Verifique a pasta DOWNLOADS (Ctrl+J)'),
          backgroundColor: Colors.blueAccent,
          duration: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('❌ Erro na exportação CSV: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  void _exportarExcel(List<Produto> produtos) {
    try {
      debugPrint('>>> [ProdutosPage] Iniciando exportação Excel...');
      if (produtos.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nenhum produto filtrado para exportar')),
        );
        return;
      }
      ExcelExportService.exportarProdutos(produtos);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✓ Exportação concluída! Verifique a pasta DOWNLOADS (Ctrl+J)'),
          backgroundColor: Colors.green,
          duration: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('❌ Erro na exportação Excel: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  void _abrirInventarioContabilidade() {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        title: const Text(
          'Gerar Inventário',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Escolha o tipo de inventário que deseja gerar para a contabilidade:',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              _gerarInventario(isRetroativo: false);
            },
            child: const Text('ESTOQUE ATUAL'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              final data = await showDatePicker(
                context: context,
                initialDate: DateTime(DateTime.now().year - 1, 12, 31),
                firstDate: DateTime(2023),
                lastDate: DateTime(DateTime.now().year, 12, 31),
                helpText: 'Selecione a data do inventário retroativo',
              );
              if (data != null) {
                _gerarInventario(isRetroativo: true, dataAlvo: data);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber.shade700,
            ),
            child: const Text('ESTOQUE RETROATIVO'),
          ),
        ],
      ),
    );
  }

  Widget _campoBusca() {
    return TextField(
      controller: _buscaController,
      focusNode: _buscaFocusNode,
      onChanged: (v) {
        setState(() {
          _busca = v;
          _resetPaginacao();
        });
      },
      style: const TextStyle(color: Colors.white, fontSize: 15),
      decoration: InputDecoration(
        hintText: 'Buscar produtos...',
        hintStyle: TextStyle(color: Colors.white.withOpacity(0.5)),
        border: InputBorder.none,
        isDense: true,
      ),
    );
  }

  Widget _limparBusca() {
    return IconButton(
      icon: const Icon(Icons.close, size: 18),
      tooltip: 'Limpar busca',
      onPressed: () {
        _buscaController.clear();
        setState(() {
          _busca = '';
          _resetPaginacao();
        });
      },
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(),
    );
  }

  /// Contagem de itens. No celular usa o formato compacto ("filtrados/total")
  /// para não competir com o campo de busca; o detalhe fica no tooltip.
  Widget _chipContagens(
    DataService service,
    List<Produto> produtosFiltrados, {
    bool compacto = false,
  }) {
    final total = service.produtos.length;
    final filtrados = produtosFiltrados.length;
    final temFiltro = filtrados < total;
    final decoracao = BoxDecoration(
      color: Colors.blueAccent.withOpacity(0.2),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.blueAccent.withOpacity(0.4)),
    );

    if (compacto) {
      return Tooltip(
        message: temFiltro
            ? 'Total: $total • Filtrados: $filtrados'
            : 'Total: $total',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: decoracao,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.inventory_2_outlined,
                color: Colors.blueAccent.withOpacity(0.8),
                size: 13,
              ),
              const SizedBox(width: 4),
              Text(
                temFiltro ? '$filtrados/$total' : '$total',
                style: const TextStyle(
                  color: Colors.blueAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: decoracao,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.inventory_2_outlined,
            color: Colors.blueAccent.withOpacity(0.8),
            size: 14,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              'Total: $total',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.blueAccent,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          if (temFiltro) ...[
            const SizedBox(width: 6),
            Container(
              width: 1,
              height: 12,
              color: Colors.blueAccent.withOpacity(0.3),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                'Filtrados: $filtrados',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.blueAccent.withOpacity(0.7),
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _botaoOrdenacao() {
    return PopupMenuButton<SortOption>(
      icon: Icon(
        _sortOption == SortOption.codigo
            ? Icons.tag
            : _sortOption == SortOption.nome
                ? Icons.sort_by_alpha
                : _sortOption == SortOption.recentes
                    ? Icons.history
                    : _sortOption == SortOption.grupo
                        ? Icons.category_outlined
                        : Icons.straighten,
        color: Colors.blueAccent,
        size: 20,
      ),
      tooltip: 'Ordenar produtos',
      onSelected: (option) => setState(() => _sortOption = option),
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: SortOption.codigo,
          child: Row(children: [
            Icon(Icons.tag, size: 16),
            SizedBox(width: 8),
            Text('Código'),
          ]),
        ),
        const PopupMenuItem(
          value: SortOption.nome,
          child: Row(children: [
            Icon(Icons.sort_by_alpha, size: 16),
            SizedBox(width: 8),
            Text('Nome (A-Z)'),
          ]),
        ),
        const PopupMenuItem(
          value: SortOption.recentes,
          child: Row(children: [
            Icon(Icons.history, size: 16),
            SizedBox(width: 8),
            Text('Recentes'),
          ]),
        ),
        const PopupMenuItem(
          value: SortOption.grupo,
          child: Row(children: [
            Icon(Icons.category_outlined, size: 16),
            SizedBox(width: 8),
            Text('Grupo'),
          ]),
        ),
        const PopupMenuItem(
          value: SortOption.unidade,
          child: Row(children: [
            Icon(Icons.straighten, size: 16),
            SizedBox(width: 8),
            Text('Unidade'),
          ]),
        ),
      ],
    );
  }

  Widget _botaoFiltroGrupo(DataService service) {
    return PopupMenuButton<String?>(
      icon: Icon(
        Icons.category,
        color: _filtroGrupo != null ? Colors.purpleAccent : Colors.white60,
        size: 20,
      ),
      tooltip: 'Filtrar por Grupo',
      onSelected: (v) => setState(() {
        _filtroGrupo = v;
        _resetPaginacao();
      }),
      itemBuilder: (context) {
        final grupos = service.produtos
            .map((p) => p.grupo)
            .where((g) => g.isNotEmpty)
            .toSet()
            .toList();
        grupos.sort();
        return [
          const PopupMenuItem(value: null, child: Text('Todos os Grupos')),
          ...grupos.map((g) => PopupMenuItem(value: g, child: Text(g))),
        ];
      },
    );
  }

  Widget _botaoFiltroUnidade(DataService service) {
    return PopupMenuButton<String?>(
      icon: Icon(
        Icons.straighten,
        color: _filtroUnidade != null ? Colors.tealAccent : Colors.white60,
        size: 20,
      ),
      tooltip: 'Filtrar por Unidade',
      onSelected: (v) => setState(() {
        _filtroUnidade = v;
        _resetPaginacao();
      }),
      itemBuilder: (context) {
        final unidades = service.produtos
            .map((p) => p.unidade)
            .where((u) => u.isNotEmpty)
            .toSet()
            .toList();
        unidades.sort();
        return [
          const PopupMenuItem(value: null, child: Text('Todas as Unidades')),
          ...unidades.map((u) => PopupMenuItem(value: u, child: Text(u))),
        ];
      },
    );
  }

  Widget _botaoFiltroStatus() {
    return PopupMenuButton<bool?>(
      icon: Icon(
        Icons.toggle_on,
        color: _filtroAtivo == false
            ? Colors.redAccent
            : (_filtroAtivo == true ? Colors.greenAccent : Colors.white60),
        size: 22,
      ),
      tooltip: 'Filtrar por Status',
      onSelected: (v) {
        setState(() {
          _filtroAtivo = v;
          _resetPaginacao();
        });
      },
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: null,
          child: Row(children: [
            Icon(Icons.select_all, size: 16, color: Colors.white70),
            SizedBox(width: 8),
            Text('Todos', style: TextStyle(color: Colors.white)),
          ]),
        ),
        const PopupMenuItem(
          value: true,
          child: Row(children: [
            Icon(Icons.check_circle, size: 16, color: Colors.greenAccent),
            SizedBox(width: 8),
            Text('Ativos no PDV', style: TextStyle(color: Colors.greenAccent)),
          ]),
        ),
        const PopupMenuItem(
          value: false,
          child: Row(children: [
            Icon(Icons.cancel, size: 16, color: Colors.redAccent),
            SizedBox(width: 8),
            Text('Desativados do PDV', style: TextStyle(color: Colors.redAccent)),
          ]),
        ),
      ],
    );
  }

  Widget _botaoFiltroEstoque() {
    return PopupMenuButton<int?>(
      icon: Icon(
        Icons.filter_list,
        color: _filtroEstoque != null ? Colors.orangeAccent : Colors.white60,
        size: 22,
      ),
      color: const Color(0xFF1A1A2E),
      tooltip: 'Filtrar por Estoque',
      onSelected: (v) {
        setState(() {
          _filtroEstoque = v;
          _resetPaginacao();
        });
      },
      itemBuilder: (context) => [
        const PopupMenuItem(
          value: null,
          child: Text('Todos os Itens', style: TextStyle(color: Colors.white)),
        ),
        const PopupMenuItem(
          value: 10,
          child: Text('Estoque Baixo (<10)',
              style: TextStyle(color: Colors.redAccent)),
        ),
        const PopupMenuItem(
          value: 20,
          child: Text('Estoque Médio (<20)',
              style: TextStyle(color: Colors.orangeAccent)),
        ),
      ],
    );
  }

  void _showForm(BuildContext context, {Produto? produto, bool isClone = false}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return produto_form.ProdutoServicoForm(
          item: produto,
          onSave: (newProduto) async {
            final service = Provider.of<DataService>(context, listen: false);
            if (produto == null || isClone) {
              await service.addProduto(newProduto);
            } else {
              await service.updateProduto(newProduto);
            }
            // Invalidar cache após salvar
            if (mounted) {
              setState(() {});
              Navigator.pop(context);
            }
          },
        );
      },
    );
  }

  /// Abre o editor de etiqueta do produto.
  void _abrirEditorEtiqueta(Produto produto) {
    final empresa =
        Provider.of<DataService>(context, listen: false).empresaAtual;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EditorEtiquetaPage(produto: produto, empresa: empresa),
      ),
    );
  }

  /// Pergunta quais produtos etiquetar e abre o editor de etiqueta.
  ///
  /// Aceita marcar vários produtos de uma vez; com mais de um selecionado
  /// entra no modo lote (uma etiqueta por produto, mesmo layout).
  Future<void> _escolherProdutoParaEtiqueta(List<Produto> produtos) async {
    if (produtos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nenhum produto para etiquetar.')),
      );
      return;
    }

    final escolhidos = await showModalBottomSheet<List<Produto>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFF1A1A2E),
      builder: (_) => _SeletorProdutoEtiqueta(produtos: produtos),
    );

    if (escolhidos == null || escolhidos.isEmpty || !mounted) return;

    if (escolhidos.length == 1) {
      _abrirEditorEtiqueta(escolhidos.first);
      return;
    }

    final empresa =
        Provider.of<DataService>(context, listen: false).empresaAtual;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EditorEtiquetaPage.lote(
          produtos: escolhidos,
          empresa: empresa,
          titulo: 'Etiquetas • ${escolhidos.length} produtos',
        ),
      ),
    );
  }

  /// Abre o editor de etiquetas para os produtos marcados na seleção em massa.
  void _etiquetarSelecionados(DataService service) {
    final produtos = service.produtos
        .where((produto) => _selecionados.contains(produto.id))
        .toList();

    if (produtos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Selecione ao menos um produto.')),
      );
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EditorEtiquetaPage.lote(
          produtos: produtos,
          empresa: service.empresaAtual,
        ),
      ),
    );
  }

  /// Mesma regra do [PermissionWidget]: admin/master/gerente (e o usuário
  /// "user") têm acesso a tudo; os demais dependem da permissão.
  bool _podeNoTopo(TipoPermissao permissao) {
    final usuario =
        Provider.of<AuthService>(context, listen: false).usuarioAtual;
    if (usuario != null &&
        (usuario.isAdmin ||
            usuario.isMaster ||
            usuario.isGerente ||
            usuario.email.toLowerCase() == 'user')) {
      return true;
    }
    return PermissionService().temPermissao(usuario, permissao);
  }

  bool _temAcesso(_AcaoProdutos acao) =>
      acao.permissao == null || _podeNoTopo(acao.permissao!);

  void _alternarModoSelecao() {
    setState(() {
      _modoSelecao = !_modoSelecao;
      if (!_modoSelecao) _selecionados.clear();
    });
  }

  void _selecionarTodos(List<Produto> produtos) {
    setState(() {
      if (_selecionados.length == produtos.length) {
        _selecionados.clear();
      } else {
        _selecionados.addAll(produtos.map((p) => p.id));
      }
    });
  }

  /// Ações de navegação do topo. No celular entram no menu "⋮".
  List<_AcaoProdutos> _acoesPrincipaisDoTopo(
    BuildContext context,
    DataService service,
  ) {
    return [
      _AcaoProdutos(
        rotulo: 'Produção / Manufatura',
        icone: Icons.engineering,
        cor: Colors.orangeAccent,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ProducaoPage()),
          );
        },
      ),
      _AcaoProdutos(
        rotulo: 'Diagnóstico e Sincronização',
        icone: Icons.sync_rounded,
        cor: Colors.blueAccent,
        onPressed: () => _showSyncDiagnostics(context, service),
      ),
    ];
  }

  /// Ações de estoque/relatórios/exportação. No desktop viram ícones; no
  /// celular entram no menu "⋮".
  List<_AcaoProdutos> _acoesSecundariasDoTopo(
    BuildContext context,
    DataService service,
    List<Produto> produtosFiltrados,
  ) {
    final qtdReposicao = service.produtos
        .where((p) =>
            (p.estoqueMinimo > 0 && p.estoque <= p.estoqueMinimo) ||
            p.estoque <= 0)
        .length;
    final qtdValidade = service.contarProdutosComValidadeCritica(dias: 30);

    return [
      _AcaoProdutos(
        rotulo: 'Relatório de Reposição',
        icone: Icons.assignment_late_outlined,
        cor: Colors.white70,
        permissao: TipoPermissao.estoqueVisualizar,
        contador: qtdReposicao,
        corContador: Colors.redAccent,
        contadorExtra: qtdValidade,
        corContadorExtra: Colors.orangeAccent,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const EstoqueReposicaoPage()),
          );
        },
      ),
      _AcaoProdutos(
        rotulo: 'Imprimir Etiqueta de Preço',
        icone: Icons.sell_outlined,
        cor: Colors.greenAccent,
        permissao: TipoPermissao.produtosVisualizar,
        onPressed: () => _escolherProdutoParaEtiqueta(produtosFiltrados),
      ),
      _AcaoProdutos(
        rotulo: 'Imprimir Inventário p/ Contagem',
        icone: Icons.print_outlined,
        cor: Colors.white,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: () =>
            _imprimirInventarioContagem(context, service, produtosFiltrados),
      ),
      _AcaoProdutos(
        rotulo: 'Inventário da Loja',
        icone: Icons.fact_check_outlined,
        cor: Colors.tealAccent,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const InventarioPage()),
          );
        },
      ),
      _AcaoProdutos(
        rotulo: 'Quebras e Perdas',
        icone: Icons.broken_image_outlined,
        cor: Colors.orangeAccent,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const QuebrasPage()),
          );
        },
      ),
      _AcaoProdutos(
        rotulo: 'Consumo Interno da Loja',
        icone: Icons.store_mall_directory_outlined,
        cor: Colors.lightBlueAccent,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const ConsumoInternoPage()),
          );
        },
      ),
      _AcaoProdutos(
        rotulo: 'Relatório Geral de Estoque',
        icone: Icons.analytics_outlined,
        cor: Colors.white70,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const EstoqueRelatorioGeralPage()),
          );
        },
      ),
      _AcaoProdutos(
        rotulo: 'Exportar CSV para E-commerce',
        icone: Icons.shopping_cart_checkout_rounded,
        cor: Colors.blueAccent,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: () => _exportarCsv(produtosFiltrados),
      ),
      _AcaoProdutos(
        rotulo: 'Inventário p/ Contabilidade (Custo)',
        icone: Icons.account_balance_rounded,
        cor: Colors.amberAccent,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: _abrirInventarioContabilidade,
      ),
      _AcaoProdutos(
        rotulo: 'Exportar para Excel',
        icone: Icons.file_download_outlined,
        cor: Colors.greenAccent,
        permissao: TipoPermissao.estoqueVisualizar,
        onPressed: () => _exportarExcel(produtosFiltrados),
      ),
      _AcaoProdutos(
        rotulo: 'Ajuste Geral • Estoque e Preço',
        icone: Icons.tune_rounded,
        cor: Colors.orangeAccent,
        permissao: TipoPermissao.estoqueEntrada,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AjusteEstoqueMassaPage()),
          );
        },
      ),
      _AcaoProdutos(
        rotulo: 'Entrada Rápida',
        icone: Icons.playlist_add,
        cor: Theme.of(context).colorScheme.onPrimary,
        permissao: TipoPermissao.estoqueEntrada,
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const EntradaRapidaProdutosPage()),
          );
        },
      ),
    ];
  }

  /// Barra do desktop: todos os ícones, na mesma ordem de antes.
  List<Widget> _acoesDoTopoDesktop(
    BuildContext context,
    DataService service,
    List<Produto> produtosFiltrados,
  ) {
    return [
      for (final acao in _acoesPrincipaisDoTopo(context, service))
        if (_temAcesso(acao)) _botaoDaAcao(acao),
      IconButton(
        icon: Icon(
          _modoSelecao ? Icons.check_circle : Icons.edit_note_rounded,
          color: _modoSelecao ? Colors.greenAccent : Colors.white70,
        ),
        tooltip: _modoSelecao ? 'Finalizar Seleção' : 'Edição em Massa',
        onPressed: _alternarModoSelecao,
      ),
      if (_modoSelecao) ...[
        IconButton(
          icon: Icon(
            _selecionados.length == produtosFiltrados.length
                ? Icons.deselect
                : Icons.select_all,
            color: Colors.white70,
          ),
          tooltip: 'Selecionar Todos',
          onPressed: () => _selecionarTodos(produtosFiltrados),
        ),
        if (_selecionados.isNotEmpty) ...[
          IconButton(
            icon: const Icon(Icons.bolt_rounded, color: Colors.yellowAccent),
            tooltip: 'Edição Rápida da Lista',
            onPressed: () => _mostrarQuickListEdit(context, service),
          ),
          IconButton(
            icon: const Icon(
              Icons.auto_fix_high_rounded,
              color: Colors.orangeAccent,
            ),
            tooltip: 'Alterar Selecionados (Massa)',
            onPressed: () => _mostrarDialogEdicaoEmMassa(context, service),
          ),
          IconButton(
            icon: const Icon(Icons.sell_outlined, color: Colors.greenAccent),
            tooltip: 'Imprimir etiquetas dos selecionados',
            onPressed: () => _etiquetarSelecionados(service),
          ),
        ],
      ],
      for (final acao in _acoesSecundariasDoTopo(context, service, produtosFiltrados))
        if (_temAcesso(acao)) _botaoDaAcao(acao),
      if (_podeNoTopo(TipoPermissao.produtosCriar))
        IconButton(
          icon: Icon(Icons.add, color: Theme.of(context).colorScheme.onPrimary),
          tooltip: 'Novo produto',
          onPressed: () => _showForm(context),
        ),
    ];
  }

  /// Barra do celular: só o "novo produto" (ou a seleção) e o menu "⋮".
  List<Widget> _acoesDoTopoCelular(
    BuildContext context,
    DataService service,
    List<Produto> produtosFiltrados,
  ) {
    return [
      if (_modoSelecao) ...[
        IconButton(
          icon: const Icon(Icons.check_circle, color: Colors.greenAccent),
          tooltip: 'Finalizar Seleção',
          onPressed: _alternarModoSelecao,
        ),
        IconButton(
          icon: Icon(
            _selecionados.length == produtosFiltrados.length
                ? Icons.deselect
                : Icons.select_all,
            color: Colors.white70,
          ),
          tooltip: 'Selecionar Todos',
          onPressed: () => _selecionarTodos(produtosFiltrados),
        ),
      ],
      if (!_modoSelecao && _podeNoTopo(TipoPermissao.produtosCriar))
        IconButton(
          icon: Icon(Icons.add, color: Theme.of(context).colorScheme.onPrimary),
          tooltip: 'Novo produto',
          onPressed: () => _showForm(context),
        ),
      PopupMenuButton<_AcaoProdutos>(
        tooltip: 'Mais ações',
        icon: const Icon(Icons.more_vert, color: Colors.white),
        onSelected: (acao) => acao.onPressed(),
        itemBuilder: (menuContext) {
          final principais = _acoesPrincipaisDoTopo(context, service)
              .where(_temAcesso)
              .toList();
          final selecao = <_AcaoProdutos>[
            if (!_modoSelecao)
              _AcaoProdutos(
                rotulo: 'Selecionar para edição em massa',
                icone: Icons.edit_note_rounded,
                cor: Colors.white70,
                onPressed: _alternarModoSelecao,
              ),
            if (_modoSelecao && _selecionados.isNotEmpty) ...[
              _AcaoProdutos(
                rotulo: 'Edição rápida da lista',
                icone: Icons.bolt_rounded,
                cor: Colors.yellowAccent,
                onPressed: () => _mostrarQuickListEdit(context, service),
              ),
              _AcaoProdutos(
                rotulo: 'Alterar selecionados (em massa)',
                icone: Icons.auto_fix_high_rounded,
                cor: Colors.orangeAccent,
                onPressed: () => _mostrarDialogEdicaoEmMassa(context, service),
              ),
              _AcaoProdutos(
                rotulo: 'Imprimir etiquetas dos selecionados',
                icone: Icons.sell_outlined,
                cor: Colors.greenAccent,
                onPressed: () => _etiquetarSelecionados(service),
              ),
            ],
          ];
          final secundarias =
              _acoesSecundariasDoTopo(context, service, produtosFiltrados)
                  .where(_temAcesso)
                  .toList();

          PopupMenuItem<_AcaoProdutos> item(_AcaoProdutos acao) =>
              PopupMenuItem<_AcaoProdutos>(
                value: acao,
                child: _itemDoMenu(acao),
              );

          return [
            for (final acao in principais) item(acao),
            if (selecao.isNotEmpty) ...[
              const PopupMenuDivider(),
              for (final acao in selecao) item(acao),
            ],
            if (secundarias.isNotEmpty) ...[
              if (principais.isNotEmpty || selecao.isNotEmpty)
                const PopupMenuDivider(),
              for (final acao in secundarias) item(acao),
            ],
          ];
        },
      ),
    ];
  }

  Widget _botaoDaAcao(_AcaoProdutos acao) {
    final botao = IconButton(
      icon: Icon(acao.icone, color: acao.cor ?? Colors.white70),
      tooltip: acao.rotulo,
      onPressed: acao.onPressed,
    );
    final primeiro = acao.contador ?? 0;
    final segundo = acao.contadorExtra ?? 0;
    if (primeiro <= 0 && segundo <= 0) return botao;
    return Stack(
      children: [
        botao,
        if (primeiro > 0)
          Positioned(
            right: 8,
            top: 8,
            child: _seloContagem(
              primeiro,
              acao.corContador ?? Colors.redAccent,
            ),
          ),
        if (segundo > 0)
          Positioned(
            right: 28,
            top: 8,
            child: _seloContagem(
              segundo,
              acao.corContadorExtra ?? Colors.orangeAccent,
            ),
          ),
      ],
    );
  }

  Widget _seloContagem(int valor, Color cor) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: cor,
        borderRadius: BorderRadius.circular(6),
      ),
      constraints: const BoxConstraints(minWidth: 14, minHeight: 14),
      child: Text(
        valor.toString(),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 8,
          fontWeight: FontWeight.bold,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _itemDoMenu(_AcaoProdutos acao) {
    final primeiro = acao.contador ?? 0;
    final segundo = acao.contadorExtra ?? 0;
    return SizedBox(
      width: 240,
      child: Row(
        children: [
          Icon(acao.icone, color: acao.cor ?? Colors.white70, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              acao.rotulo,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
          if (primeiro > 0) ...[
            const SizedBox(width: 8),
            _seloContagem(primeiro, acao.corContador ?? Colors.redAccent),
          ],
          if (segundo > 0) ...[
            const SizedBox(width: 6),
            _seloContagem(segundo, acao.corContadorExtra ?? Colors.orangeAccent),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Usar listen: true para atualizar automaticamente quando os dados mudarem
    final service = Provider.of<DataService>(context, listen: true);

    // Hash para detectar edições de preço/estoque (updatedAt do produto mais recente)
    final currentUpdateHash = service.produtos.isEmpty
        ? 0
        : service.produtos
            .map((p) => p.updatedAt?.millisecondsSinceEpoch ?? p.createdAt?.millisecondsSinceEpoch ?? 0)
            .reduce((a, b) => a > b ? a : b);

    // Lógica de cache para evitar re-filtrar e re-ordenar 6 mil itens em cada frame
    if (_cacheFiltrados.isEmpty || 
        _cacheBusca != _busca || 
        _cacheEstoque != _filtroEstoque || 
        _cacheGrupo != _filtroGrupo || 
        _cacheUnidade != _filtroUnidade ||
        _cacheAtivo != _filtroAtivo ||
        _cacheSort != _sortOption ||
        _cacheTotalService != service.produtos.length ||
        _cacheUpdateHash != currentUpdateHash) {
      
      // Mesma busca do PDV (BuscaProdutos): palavras em qualquer ordem, sem
      // acento, aceitando pedaço de palavra e pequenos erros de digitação.
      // Antes a frase digitada era comparada inteira como prefixo de UMA
      // palavra, então "magnus cat" não achava "MAGNUS GATOS CASTRADOS".
      final termosBusca =
          _busca.trim().isEmpty ? const <String>[] : BuscaProdutos.termos(_busca);
      final consultaNorm = BuscaProdutos.normalizar(_busca);

      _cacheFiltrados = service.produtos.where((p) {
        if (_filtroEstoque != null && p.estoque >= _filtroEstoque!) return false;
        if (_filtroGrupo != null && p.grupo != _filtroGrupo) return false;
        if (_filtroUnidade != null && p.unidade != _filtroUnidade) return false;
        if (_filtroAtivo != null && p.ativo != _filtroAtivo) return false;

        if (termosBusca.isEmpty) return true;

        return BuscaProdutos.pontuar(p, termosBusca, consultaNorm) > 0;
      }).toList();

      // Ordenação
      _cacheFiltrados.sort((a, b) {
        switch (_sortOption) {
          case SortOption.nome:
            return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
          case SortOption.recentes:
            final dateA = a.updatedAt ?? a.createdAt ?? DateTime(2000);
            final dateB = b.updatedAt ?? b.createdAt ?? DateTime(2000);
            return dateB.compareTo(dateA); 
          case SortOption.grupo:
            final grupoCompare = a.grupo.toLowerCase().compareTo(b.grupo.toLowerCase());
            if (grupoCompare != 0) return grupoCompare;
            return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
          case SortOption.unidade:
            final unidadeCompare = a.unidade.toLowerCase().compareTo(b.unidade.toLowerCase());
            if (unidadeCompare != 0) return unidadeCompare;
            return a.nome.toLowerCase().compareTo(b.nome.toLowerCase());
          case SortOption.codigo:
          default:
            final numA = int.tryParse(a.codigo?.replaceAll(RegExp(r'[^0-9]'), '') ?? '0') ?? 0;
            final numB = int.tryParse(b.codigo?.replaceAll(RegExp(r'[^0-9]'), '') ?? '0') ?? 0;
            return numA.compareTo(numB);
        }
      });

      // Atualizar chaves de cache
      _cacheBusca = _busca;
      _cacheEstoque = _filtroEstoque;
      _cacheGrupo = _filtroGrupo;
      _cacheUnidade = _filtroUnidade;
      _cacheAtivo = _filtroAtivo;
      _cacheSort = _sortOption;
      _cacheTotalService = service.produtos.length;
      _cacheUpdateHash = currentUpdateHash;
    }

    final produtosFiltrados = _cacheFiltrados;
    _produtosVisiveis = produtosFiltrados;
    final ehCelular = MediaQuery.sizeOf(context).width < 700;

    return AppTheme.appBackground(
      child: Scaffold(
        appBar: CustomAppBar(
          title: 'Produtos • ${service.empresaAtual?.nomeExibicao ?? 'Catálogo'}${service.empresaAtual != null ? ' (${service.empresaAtual!.idCurto})' : ''}',
          actions: ehCelular
              ? _acoesDoTopoCelular(context, service, produtosFiltrados)
              : _acoesDoTopoDesktop(context, service, produtosFiltrados),
        ),
        body: Column(
          children: [
                    // Barra de busca minimalista
            Container(
              margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              padding: EdgeInsets.fromLTRB(16, ehCelular ? 6 : 0, 12, ehCelular ? 6 : 0),
              height: ehCelular ? null : 54,
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white.withOpacity(0.1)),
              ),
              child: ehCelular
                  // No celular o campo fica na primeira linha e os filtros na
                  // segunda (com rolagem horizontal), para nada estourar.
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: 44,
                          child: Row(
                            children: [
                              Icon(Icons.search,
                                  color: Colors.white.withOpacity(0.6), size: 22),
                              const SizedBox(width: 8),
                              Expanded(child: _campoBusca()),
                              if (_busca.isNotEmpty) _limparBusca(),
                            ],
                          ),
                        ),
                        const Divider(height: 1, color: Colors.white10),
                        SizedBox(
                          height: 44,
                          child: Row(
                            children: [
                              _chipContagens(service, produtosFiltrados,
                                  compacto: true),
                              const SizedBox(width: 8),
                              Expanded(
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      _botaoOrdenacao(),
                                      const VerticalDivider(
                                          width: 12,
                                          indent: 14,
                                          endIndent: 14,
                                          color: Colors.white10),
                                      _botaoFiltroGrupo(service),
                                      const VerticalDivider(
                                          width: 12,
                                          indent: 14,
                                          endIndent: 14,
                                          color: Colors.white10),
                                      _botaoFiltroUnidade(service),
                                      const VerticalDivider(
                                          width: 12,
                                          indent: 14,
                                          endIndent: 14,
                                          color: Colors.white10),
                                      _botaoFiltroStatus(),
                                      const VerticalDivider(
                                          width: 12,
                                          indent: 14,
                                          endIndent: 14,
                                          color: Colors.white10),
                                      _botaoFiltroEstoque(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Icon(Icons.search,
                            color: Colors.white.withOpacity(0.6), size: 22),
                        const SizedBox(width: 8),
                        Flexible(
                            child: _chipContagens(service, produtosFiltrados)),
                        const SizedBox(width: 12),
                        Expanded(child: _campoBusca()),
                        if (_busca.isNotEmpty) _limparBusca(),
                        const VerticalDivider(
                            width: 20,
                            indent: 14,
                            endIndent: 14,
                            color: Colors.white10),
                        _botaoOrdenacao(),
                        const VerticalDivider(
                            width: 12,
                            indent: 14,
                            endIndent: 14,
                            color: Colors.white10),
                        _botaoFiltroGrupo(service),
                        const VerticalDivider(
                            width: 12,
                            indent: 14,
                            endIndent: 14,
                            color: Colors.white10),
                        _botaoFiltroUnidade(service),
                        const VerticalDivider(
                            width: 12,
                            indent: 14,
                            endIndent: 14,
                            color: Colors.white10),
                        _botaoFiltroStatus(),
                        const VerticalDivider(
                            width: 12,
                            indent: 14,
                            endIndent: 14,
                            color: Colors.white10),
                        _botaoFiltroEstoque(),
                      ],
                    ),
            ),
            if (_filtroEstoque != null || _filtroGrupo != null || _filtroAtivo != null)
              Padding(
                padding: const EdgeInsets.only(left: 16, bottom: 8, right: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (_filtroEstoque != null)
                      ChoiceChip(
                        label: Text('Estoque < $_filtroEstoque', style: const TextStyle(fontSize: 11, color: Colors.white)),
                        selected: true,
                        onSelected: (_) => setState(() => _filtroEstoque = null),
                        backgroundColor: Colors.orange.shade900.withOpacity(0.4),
                        selectedColor: Colors.orange.shade800,
                        avatar: const Icon(Icons.close, size: 14, color: Colors.white),
                        padding: EdgeInsets.zero,
                      ),
                    if (_filtroGrupo != null)
                      ChoiceChip(
                        label: Text('Grupo: $_filtroGrupo', style: const TextStyle(fontSize: 11, color: Colors.white)),
                        selected: true,
                        onSelected: (_) => setState(() => _filtroGrupo = null),
                        backgroundColor: Colors.purple.shade900.withOpacity(0.4),
                        selectedColor: Colors.purple.shade800,
                        avatar: const Icon(Icons.close, size: 14, color: Colors.white),
                        padding: EdgeInsets.zero,
                      ),
                    if (_filtroUnidade != null)
                      ChoiceChip(
                        label: Text('Unidade: $_filtroUnidade', style: const TextStyle(fontSize: 11, color: Colors.white)),
                        selected: true,
                        onSelected: (_) => setState(() => _filtroUnidade = null),
                        backgroundColor: Colors.teal.shade900.withOpacity(0.4),
                        selectedColor: Colors.teal.shade800,
                        avatar: const Icon(Icons.close, size: 14, color: Colors.white),
                        padding: EdgeInsets.zero,
                      ),
                    if (_filtroAtivo != null)
                      ChoiceChip(
                        label: Text(_filtroAtivo == true ? 'Ativos no PDV' : 'Desativados do PDV', style: const TextStyle(fontSize: 11, color: Colors.white)),
                        selected: true,
                        onSelected: (_) => setState(() => _filtroAtivo = null),
                        backgroundColor: _filtroAtivo == true ? Colors.green.shade900.withOpacity(0.4) : Colors.red.shade900.withOpacity(0.4),
                        selectedColor: _filtroAtivo == true ? Colors.green.shade800 : Colors.red.shade800,
                        avatar: const Icon(Icons.close, size: 14, color: Colors.white),
                        padding: EdgeInsets.zero,
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: produtosFiltrados.isEmpty
                  ? Center(
                      child: Text(
                        _filtroEstoque != null
                            ? 'Nenhum produto com estoque menor que $_filtroEstoque'
                            : 'Nenhum produto encontrado.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onPrimary.withOpacity(0.7),
                        ),
                      ),
                    )
                  : Focus(
                        autofocus: true,
                        onKeyEvent: (node, event) {
                          if (event is KeyDownEvent || event is KeyRepeatEvent) {
                            if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                              _moverSelecao(1);
                              return KeyEventResult.handled;
                            } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                              _moverSelecao(-1);
                              return KeyEventResult.handled;
                            } else if (event.logicalKey == LogicalKeyboardKey.enter || 
                                       event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                              if (_selectedIndex >= 0 && _selectedIndex < produtosFiltrados.length) {
                                final p = produtosFiltrados[_selectedIndex];
                                if (_modoSelecao) {
                                  setState(() {
                                    if (_selecionados.contains(p.id)) _selecionados.remove(p.id);
                                    else _selecionados.add(p.id);
                                  });
                                } else {
                                  _iniciarEdicaoRapida(p);
                                }
                              }
                              return KeyEventResult.handled;
                            } else if (event.logicalKey == LogicalKeyboardKey.escape) {
                              if (_editandoId != null) {
                                _cancelarEdicao();
                                return KeyEventResult.handled;
                              }
                            }
                          }
                          return KeyEventResult.ignored;
                        },
                        child: Scrollbar(
                          controller: _scrollController,
                          thumbVisibility: true,
                          thickness: 8,
                          radius: const Radius.circular(10),
                          child: ListView.builder(
                            controller: _scrollController,
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            itemCount: _itensVisiveis > produtosFiltrados.length 
                                ? produtosFiltrados.length 
                                : _itensVisiveis,
                        itemBuilder: (context, index) {
                          final produto = produtosFiltrados[index];
                          final itemKey = _itemKeys.putIfAbsent(
                              index, () => GlobalKey());
                          final estaEditando = _editandoId == produto.id;
                          final isSelected = _selectedIndex == index;
                          final estoqueBaixo = produto.estoque < 10;
                          final isDesativado = !produto.ativo;
  
                          if (estaEditando) {
                            return KeyedSubtree(
                              key: itemKey,
                              child: _buildEdicaoRapida(produto),
                            );
                          }

                          // No celular estes blocos descem para dentro do card,
                          // liberando largura para o nome e os selos.
                          final precoDoProduto = Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                _formatoMoeda.format(produto.precoAtual),
                                style: const TextStyle(
                                  color: Color(0xFF00FF9D), // Verde neon
                                  fontWeight: FontWeight.bold,
                                  fontSize: 17,
                                  // Sombras simplificadas para performance Web
                                  shadows: [
                                    Shadow(
                                        color: Color(0x8000FF9D), blurRadius: 4),
                                  ],
                                ),
                              ),
                              if (produto.promocaoAtiva)
                                Text(
                                  _formatoMoeda.format(produto.preco),
                                  style: const TextStyle(
                                    color: Colors.white24,
                                    fontSize: 10,
                                    decoration: TextDecoration.lineThrough,
                                  ),
                                ),
                            ],
                          );

                          final botaoAtivoDoProduto = GestureDetector(
                            onTap: () => _toggleAtivoProduto(produto),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 6),
                              decoration: BoxDecoration(
                                color: produto.ativo
                                    ? Colors.greenAccent.withOpacity(0.12)
                                    : Colors.redAccent.withOpacity(0.15),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: produto.ativo
                                      ? Colors.greenAccent.withOpacity(0.3)
                                      : Colors.redAccent.withOpacity(0.4),
                                  width: 1.5,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    produto.ativo
                                        ? Icons.toggle_on_rounded
                                        : Icons.toggle_off_rounded,
                                    size: 20,
                                    color: produto.ativo
                                        ? Colors.greenAccent
                                        : Colors.redAccent,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    produto.ativo ? 'ATIVO' : 'OFF',
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.bold,
                                      color: produto.ativo
                                          ? Colors.greenAccent
                                          : Colors.redAccent,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );

                          final menuDoProduto = PopupMenuButton<String>(
                            icon: const Icon(Icons.more_vert,
                                color: Colors.white30, size: 20),
                            color: const Color(0xFF1A1A2E),
                            onSelected: (v) {
                              if (v == 'edit') {
                                _showForm(context, produto: produto);
                              }
                              if (v == 'clone') _clonarProduto(produto);
                              if (v == 'copy') _copiarDescricao(produto);
                              if (v == 'etiqueta') _abrirEditorEtiqueta(produto);
                              if (v == 'del') _confirmarExclusao(produto);
                            },
                            itemBuilder: (context) => [
                              const PopupMenuItem(
                                value: 'edit',
                                child: Row(children: [
                                  Icon(Icons.edit,
                                      size: 16, color: Colors.white70),
                                  SizedBox(width: 8),
                                  Text('Editar Detalhes',
                                      style: TextStyle(color: Colors.white)),
                                ]),
                              ),
                              const PopupMenuItem(
                                value: 'clone',
                                child: Row(children: [
                                  Icon(Icons.copy_all_rounded,
                                      size: 16, color: Colors.blueAccent),
                                  SizedBox(width: 8),
                                  Text('Clonar Produto',
                                      style: TextStyle(color: Colors.white)),
                                ]),
                              ),
                              const PopupMenuItem(
                                value: 'copy',
                                child: Row(children: [
                                  Icon(Icons.copy_rounded,
                                      size: 16, color: Colors.white70),
                                  SizedBox(width: 8),
                                  Text('Copiar Texto',
                                      style: TextStyle(color: Colors.white)),
                                ]),
                              ),
                              const PopupMenuItem(
                                value: 'etiqueta',
                                child: Row(children: [
                                  Icon(Icons.sell_outlined,
                                      size: 16, color: Colors.greenAccent),
                                  SizedBox(width: 8),
                                  Text('Imprimir Etiqueta',
                                      style: TextStyle(color: Colors.white)),
                                ]),
                              ),
                              const PopupMenuItem(
                                value: 'del',
                                child: Row(children: [
                                  Icon(Icons.delete_outline,
                                      size: 16, color: Colors.redAccent),
                                  SizedBox(width: 8),
                                  Text('Excluir Produto',
                                      style: TextStyle(color: Colors.redAccent)),
                                ]),
                              ),
                            ],
                          );

                          return RepaintBoundary(
                            key: itemKey,
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 8),
                            decoration: BoxDecoration(
                              color: isSelected 
                                  ? Colors.blueAccent.withOpacity(0.15) 
                                  : (isDesativado ? Colors.redAccent.withOpacity(0.06) : Colors.white.withOpacity(0.04)),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isSelected 
                                    ? Colors.blueAccent 
                                    : (isDesativado ? Colors.redAccent.withOpacity(0.3) : Colors.white.withOpacity(0.05)),
                                width: isSelected ? 3 : 1,
                              ),
                              boxShadow: isSelected ? [
                                BoxShadow(
                                  color: Colors.blueAccent.withOpacity(0.5),
                                  blurRadius: 15,
                                  spreadRadius: 4,
                                )
                              ] : null,
                            ),
                            child: InkWell(
                              onTap: () {
                                setState(() {
                                  _selectedIndex = index;
                                });
                                if (_modoSelecao) {
                                  setState(() {
                                    if (_selecionados.contains(produto.id)) {
                                      _selecionados.remove(produto.id);
                                    } else {
                                      _selecionados.add(produto.id);
                                    }
                                  });
                                } else {
                                  _iniciarEdicaoRapida(produto);
                                }
                              },
                              onLongPress: () => _showForm(context, produto: produto),
                              onDoubleTap: () => _showForm(context, produto: produto),
                              hoverColor: Colors.blueAccent.withOpacity(0.1),
                              splashColor: Colors.blueAccent.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(16),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  children: [
                                    if (_modoSelecao)
                                      Checkbox(
                                        value: _selecionados.contains(produto.id),
                                        onChanged: (v) {
                                          setState(() {
                                            if (v == true) {
                                              _selecionados.add(produto.id);
                                            } else {
                                              _selecionados.remove(produto.id);
                                            }
                                          });
                                        },
                                        activeColor: Colors.blueAccent,
                                        side: const BorderSide(color: Colors.white24),
                                      ),
                                    if (_modoSelecao) const SizedBox(width: 4),
                                    Container(
                                      width: 52,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: Colors.blueAccent.withOpacity(0.15),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        produto.codigo?.replaceAll('COD-', '') ?? '?',
                                        style: const TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold, fontSize: 13),
                                      ),
                                    ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                produto.nome.toUpperCase(),
                                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14, letterSpacing: 0.5),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            IconButton(
                                              icon: const Icon(Icons.copy_rounded, color: Colors.white30, size: 14),
                                              tooltip: 'Copiar Descrição',
                                              onPressed: () => _copiarDescricao(produto),
                                              constraints: const BoxConstraints(),
                                              padding: const EdgeInsets.only(left: 4),
                                            ),
                                          ],
                                        ),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 4,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            // Badge de Estoque
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: estoqueBaixo ? Colors.redAccent.withOpacity(0.15) : Colors.white.withOpacity(0.08),
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(color: estoqueBaixo ? Colors.redAccent.withOpacity(0.3) : Colors.white.withOpacity(0.05)),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(estoqueBaixo ? Icons.warning_amber_rounded : Icons.inventory_2_outlined, 
                                                    size: 12, color: estoqueBaixo ? Colors.redAccent : Colors.blueAccent),
                                                  const SizedBox(width: 6),
                                                  Flexible(
                                                    child: Text('${_quantidadeCompacta(produto.estoque)} ${produto.unidade}',
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 11, 
                                                        color: estoqueBaixo ? Colors.redAccent : Colors.white,
                                                        fontWeight: FontWeight.bold,
                                                        letterSpacing: 0.5
                                                      )),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            // Badge de Grupo
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                              decoration: BoxDecoration(
                                                color: Colors.blueAccent.withOpacity(0.1),
                                                borderRadius: BorderRadius.circular(8),
                                                border: Border.all(color: Colors.blueAccent.withOpacity(0.2)),
                                              ),
                                              child: Text(produto.grupo.isEmpty ? 'GERAL' : produto.grupo.toUpperCase(),
                                                style: const TextStyle(fontSize: 10, color: Colors.blueAccent, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                                            ),
                                            // Badge de Validade/Lote
                                            if (service.lotesProdutos.any((l) => l.produtoId == produto.id)) ...[
                                                Builder(builder: (context) {
                                                final proxima = service.proximaValidade(produto.id);
                                                final temVencido = service.lotesProdutos.any((l) => l.produtoId == produto.id && l.estaVencido);
                                                final venceBreve = proxima != null && !proxima.isAfter(DateTime.now().add(const Duration(days: 30)));
                                                final corVal = temVencido
                                                    ? Colors.redAccent
                                                    : (venceBreve ? Colors.orangeAccent : Colors.greenAccent);
                                                return Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                                  decoration: BoxDecoration(
                                                    color: corVal.withOpacity(0.12),
                                                    borderRadius: BorderRadius.circular(8),
                                                    border: Border.all(color: corVal.withOpacity(0.3)),
                                                  ),
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      Icon(
                                                        temVencido
                                                            ? Icons.error
                                                            : (venceBreve ? Icons.warning_amber : Icons.event_available),
                                                        size: 11,
                                                        color: corVal,
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Text(
                                                        temVencido
                                                            ? 'VENCIDO'
                                                            : (proxima == null
                                                                ? 'LOTE'
                                                                : (venceBreve
                                                                    ? 'VENCE ${DateFormat('dd/MM').format(proxima)}'
                                                                    : 'VALIDADE OK')),
                                                        style: TextStyle(
                                                          fontSize: 9,
                                                          color: corVal,
                                                          fontWeight: FontWeight.bold,
                                                          letterSpacing: 0.5,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                              }),
                                            ],
                                            if (isDesativado) ...[
                                                Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                                decoration: BoxDecoration(
                                                  color: Colors.redAccent.withOpacity(0.15),
                                                  borderRadius: BorderRadius.circular(8),
                                                  border: Border.all(color: Colors.redAccent.withOpacity(0.3)),
                                                ),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: const [
                                                    Icon(Icons.cancel_outlined, size: 10, color: Colors.redAccent),
                                                    SizedBox(width: 4),
                                                    Text('DESATIVADO PDV',
                                                      style: TextStyle(fontSize: 9, color: Colors.redAccent, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                                                  ],
                                                ),
                                              ),
                                            ],
                                            if (produto.enviaBalanca) ...[
                                                // Badge de Balança
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                                decoration: BoxDecoration(
                                                  color: Colors.tealAccent.withOpacity(0.1),
                                                  borderRadius: BorderRadius.circular(8),
                                                  border: Border.all(color: Colors.tealAccent.withOpacity(0.2)),
                                                ),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: const [
                                                    Icon(Icons.scale, size: 10, color: Colors.tealAccent),
                                                    SizedBox(width: 4),
                                                    Text('BALANÇA',
                                                      style: TextStyle(fontSize: 9, color: Colors.tealAccent, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        if (produto.estoquePorFornecedor.isNotEmpty)
                                          Padding(
                                            padding: const EdgeInsets.only(top: 6),
                                            child: Text(
                                              produto.estoquePorFornecedor.entries
                                                  .where((e) => e.value > 0)
                                                  .map((e) => '${e.value} da ${e.key}')
                                                  .join(', '),
                                              style: const TextStyle(fontSize: 10, color: Colors.white60, fontStyle: FontStyle.italic),
                                            ),
                                          ),
                                        if (ehCelular)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 8),
                                            child: Wrap(
                                              spacing: 12,
                                              runSpacing: 6,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                precoDoProduto,
                                                botaoAtivoDoProduto,
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (ehCelular)
                                    menuDoProduto
                                  else ...[
                                    precoDoProduto,
                                    const SizedBox(width: 12),
                                    botaoAtivoDoProduto,
                                    const SizedBox(width: 4),
                                    menuDoProduto,
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEdicaoRapida(Produto produto) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.blueAccent.withOpacity(0.3)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _precoController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Preço R\$', labelStyle: TextStyle(color: Colors.white54, fontSize: 12)),
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: TextField(
                  controller: _estoqueController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Estoque', labelStyle: TextStyle(color: Colors.white54, fontSize: 12)),
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: _cancelarEdicao, child: const Text('Cancelar')),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: () => _salvarEdicaoRapida(produto),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent),
                child: const Text('SALVAR'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _confirmarExclusao(Produto produto) async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Excluir Produto'),
        content: Text('Deseja realmente excluir "${produto.nome}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(context, true), 
            child: const Text('Excluir', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );

    if (confirmar == true && mounted) {
      Provider.of<DataService>(context, listen: false).deleteProduto(produto.id);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Produto excluído')));
    }
  }
  void _mostrarDialogEdicaoEmMassa(BuildContext context, DataService service) {
    // Estados de ativação dos campos
    bool ePreco = false, eEstoque = false, eGrupo = false, eUnidade = false, eCusto = false;
    bool eNcm = false, eCfop = false, eOrigem = false, eCest = false;
    bool eIcmsAliq = false, eIcmsCst = false, eCsosn = false;
    bool ePisAliq = false, ePisCst = false, eCofinsAliq = false, eCofinsCst = false;
    bool eLoja = false, eDestaque = false, eCozinha = false, eBar = false, eBalanca = false;
    bool ePerfil = false;

    // Controladores
    final cPreco = TextEditingController(), cEstoque = TextEditingController(), cGrupo = TextEditingController();
    final cUnidade = TextEditingController(), cCusto = TextEditingController(), cNcm = TextEditingController();
    final cCfop = TextEditingController(), cOrigem = TextEditingController(), cCest = TextEditingController();
    final cIcmsAliq = TextEditingController(), cIcmsCst = TextEditingController(), cCsosn = TextEditingController();
    final cPisAliq = TextEditingController(), cPisCst = TextEditingController(), cCofinsAliq = TextEditingController(), cCofinsCst = TextEditingController();
    
    // Valores booleanos
    bool vLoja = false, vDestaque = false, vCozinha = false, vBar = false, vBalanca = false;
    String? selectedPerfilId;

    // Lista de grupos existentes para o autocomplete
    final gruposExistentes = service.produtos.map((p) => p.grupo).where((g) => g.isNotEmpty).toSet().toList();
    gruposExistentes.sort();

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDs) => AlertDialog(
          backgroundColor: const Color(0xFF0D0D15),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.blue.withOpacity(0.2))),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: Colors.orange.withOpacity(0.1), borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.auto_fix_high, color: Colors.orangeAccent),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Edição em Massa Profissional', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                    Text('${_selecionados.length} produtos serão impactados', style: TextStyle(color: Colors.blueAccent.withOpacity(0.7), fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  _buildSecaoBulk('🛒 BÁSICO & ESTOQUE', [
                    _buildCampoBulk('Preço de Venda', cPreco, ePreco, (v) => setDs(() => ePreco = v!), kType: const TextInputType.numberWithOptions(decimal: true)),
                    if (_podeVerCusto(context))
                      _buildCampoBulk('Preço de Custo', cCusto, eCusto, (v) => setDs(() => eCusto = v!), kType: const TextInputType.numberWithOptions(decimal: true)),
                    _buildCampoBulk('Estoque Atual', cEstoque, eEstoque, (v) => setDs(() => eEstoque = v!), kType: TextInputType.number),
                    _buildCampoBulk('Unidade (UN, KG, PC)', cUnidade, eUnidade, (v) => setDs(() => eUnidade = v!)),
                    // Grupo com sugestões
                    _buildCampoAutocompleteBulk('Grupo/Categoria', cGrupo, gruposExistentes, eGrupo, (v) => setDs(() => eGrupo = v!)),
                  ]),
                  
                  _buildSecaoBulk('⚖️ FISCAL & TRIBUTAÇÃO', [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          Checkbox(
                            value: ePerfil,
                            onChanged: (v) => setDs(() => ePerfil = v!),
                            activeColor: Colors.blueAccent,
                          ),
                          const Text('Perfil Tributário', style: TextStyle(color: Colors.white70, fontSize: 13)),
                          const SizedBox(width: 16),
                          Expanded(
                            child: DropdownButtonFormField<String?>(
                              value: selectedPerfilId,
                              dropdownColor: const Color(0xFF1E1E2E),
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: InputDecoration(
                                filled: true,
                                fillColor: const Color(0xFF161621),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Sem Perfil / Manual', style: TextStyle(color: Colors.white54)),
                                ),
                                ...service.perfisTributariosDoRegime.map((p) => DropdownMenuItem<String?>(
                                  value: p.id,
                                  child: Text(p.nome, style: const TextStyle(color: Colors.white)),
                                )),
                              ],
                              onChanged: ePerfil
                                  ? (v) => setDs(() {
                                        selectedPerfilId = v;
                                        // Limpa campos aplicados por um perfil anterior para não vazar valores
                                        eCfop = false;
                                        cCfop.clear();
                                        eNcm = false;
                                        cNcm.clear();
                                        eCsosn = false;
                                        cCsosn.clear();
                                        eIcmsCst = false;
                                        cIcmsCst.clear();
                                        eIcmsAliq = false;
                                        cIcmsAliq.clear();
                                        ePisCst = false;
                                        cPisCst.clear();
                                        ePisAliq = false;
                                        cPisAliq.clear();
                                        eCofinsCst = false;
                                        cCofinsCst.clear();
                                        eCofinsAliq = false;
                                        cCofinsAliq.clear();
                                        if (v != null) {
                                          PerfilTributario? perfil;
                                          for (final p in service.perfisTributariosDoRegime) {
                                            if (p.id == v) {
                                              perfil = p;
                                              break;
                                            }
                                          }
                                          if (perfil != null) {
                                            // Aplica automaticamente os valores do perfil nos campos
                                            if (perfil.cfop.isNotEmpty) {
                                              eCfop = true;
                                              cCfop.text = perfil.cfop;
                                            }
                                            if (perfil.ncm != null && perfil.ncm!.isNotEmpty) {
                                              eNcm = true;
                                              cNcm.text = perfil.ncm!;
                                            }
                                            if (perfil.csosn != null && perfil.csosn!.isNotEmpty) {
                                              eCsosn = true;
                                              cCsosn.text = perfil.csosn!;
                                            }
                                            if (perfil.icmsCst != null && perfil.icmsCst!.isNotEmpty) {
                                              eIcmsCst = true;
                                              cIcmsCst.text = perfil.icmsCst!;
                                            }
                                            if (perfil.aliquotaIcms != null) {
                                              eIcmsAliq = true;
                                              cIcmsAliq.text = perfil.aliquotaIcms!.toString();
                                            }
                                            if (perfil.pisCst != null && perfil.pisCst!.isNotEmpty) {
                                              ePisCst = true;
                                              cPisCst.text = perfil.pisCst!;
                                            }
                                            if (perfil.aliquotaPis != null) {
                                              ePisAliq = true;
                                              cPisAliq.text = perfil.aliquotaPis!.toString();
                                            }
                                            if (perfil.cofinsCst != null && perfil.cofinsCst!.isNotEmpty) {
                                              eCofinsCst = true;
                                              cCofinsCst.text = perfil.cofinsCst!;
                                            }
                                            if (perfil.aliquotaCofins != null) {
                                              eCofinsAliq = true;
                                              cCofinsAliq.text = perfil.aliquotaCofins!.toString();
                                            }
                                          }
                                        }
                                      })
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _buildCampoBulk('NCM (8 dígitos)', cNcm, eNcm, (v) => setDs(() => eNcm = v!), kType: TextInputType.number),
                    _buildCampoBulk('CFOP Padrão', cCfop, eCfop, (v) => setDs(() => eCfop = v!), kType: TextInputType.number),
                    _buildCampoBulk('Origem (0-8)', cOrigem, eOrigem, (v) => setDs(() => eOrigem = v!), kType: TextInputType.number),
                    _buildCampoBulk('CEST', cCest, eCest, (v) => setDs(() => eCest = v!), kType: TextInputType.number),
                    const Divider(color: Colors.white10, height: 24),
                    _buildCampoBulk('ICMS Alíquota (%)', cIcmsAliq, eIcmsAliq, (v) => setDs(() => eIcmsAliq = v!), kType: TextInputType.number),
                    _buildCampoBulk('ICMS CST', cIcmsCst, eIcmsCst, (v) => setDs(() => eIcmsCst = v!)),
                    _buildCampoBulk('CSOSN (Simples)', cCsosn, eCsosn, (v) => setDs(() => eCsosn = v!)),
                    const Divider(color: Colors.white10, height: 24),
                    _buildCampoBulk('PIS Alíquota (%)', cPisAliq, ePisAliq, (v) => setDs(() => ePisAliq = v!), kType: TextInputType.number),
                    _buildCampoBulk('PIS CST', cPisCst, ePisCst, (v) => setDs(() => ePisCst = v!)),
                    _buildCampoBulk('COFINS Alíquota (%)', cCofinsAliq, eCofinsAliq, (v) => setDs(() => eCofinsAliq = v!), kType: TextInputType.number),
                    _buildCampoBulk('COFINS CST', cCofinsCst, eCofinsCst, (v) => setDs(() => eCofinsCst = v!)),
                  ]),
 
                  _buildSecaoBulk('🌐 OPÇÕES ADICIONAIS', [
                    _buildSwitchBulk('Exibir no E-commerce', vLoja, eLoja, (v) => setDs(() => eLoja = v!), (val) => setDs(() => vLoja = val)),
                    _buildSwitchBulk('Produto em Destaque', vDestaque, eDestaque, (v) => setDs(() => eDestaque = v!), (val) => setDs(() => vDestaque = val)),
                    _buildSwitchBulk('Enviar para Cozinha', vCozinha, eCozinha, (v) => setDs(() => eCozinha = v!), (val) => setDs(() => vCozinha = val)),
                    _buildSwitchBulk('Enviar para o Bar', vBar, eBar, (v) => setDs(() => eBar = v!), (val) => setDs(() => vBar = val)),
                    _buildSwitchBulk('Enviar para Balança', vBalanca, eBalanca, (v) => setDs(() => eBalanca = v!), (val) => setDs(() => vBalanca = val)),
                  ]),
                ],
              ),
            ),
          ),
          actionsPadding: const EdgeInsets.all(20),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('CANCELAR', style: TextStyle(color: Colors.white54))),
            ElevatedButton(
              onPressed: () {
                for (final id in _selecionados) {
                  try {
                    final p = service.produtos.firstWhere((prod) => prod.id == id);
                    final up = p.copyWith(
                      preco: ePreco ? (double.tryParse(cPreco.text.replaceAll(',', '.')) ?? p.preco) : p.preco,
                      precoCusto: eCusto ? (double.tryParse(cCusto.text.replaceAll(',', '.')) ?? p.precoCusto) : p.precoCusto,
                      estoque: eEstoque ? (double.tryParse(cEstoque.text.replaceAll(',', '.')) ?? p.estoque) : p.estoque,
                      unidade: eUnidade ? cUnidade.text.trim() : p.unidade,
                      grupo: eGrupo ? cGrupo.text.trim() : p.grupo,
                      ncm: eNcm ? cNcm.text.trim() : p.ncm,
                      cfop: eCfop ? cCfop.text.trim() : p.cfop,
                      origem: eOrigem ? cOrigem.text.trim() : p.origem,
                      cest: eCest ? cCest.text.trim() : p.cest,
                      icmsAliquota: eIcmsAliq ? (double.tryParse(cIcmsAliq.text.replaceAll(',', '.')) ?? p.icmsAliquota) : p.icmsAliquota,
                      icmsCst: eIcmsCst ? cIcmsCst.text.trim() : p.icmsCst,
                      csosn: eCsosn ? cCsosn.text.trim() : p.csosn,
                      pisAliquota: ePisAliq ? (double.tryParse(cPisAliq.text.replaceAll(',', '.')) ?? p.pisAliquota) : p.pisAliquota,
                      pisCst: ePisCst ? cPisCst.text.trim() : p.pisCst,
                      cofinsAliquota: eCofinsAliq ? (double.tryParse(cCofinsAliq.text.replaceAll(',', '.')) ?? p.cofinsAliquota) : p.cofinsAliquota,
                      cofinsCst: eCofinsCst ? cCofinsCst.text.trim() : p.cofinsCst,
                      exibirNaLoja: eLoja ? vLoja : p.exibirNaLoja,
                      emDestaque: eDestaque ? vDestaque : p.emDestaque,
                      paraCozinha: eCozinha ? vCozinha : p.paraCozinha,
                      paraBar: eBar ? vBar : p.paraBar,
                      enviaBalanca: eBalanca ? vBalanca : p.enviaBalanca,
                      perfilTributarioId: ePerfil ? selectedPerfilId : p.perfilTributarioId,
                      updatedAt: DateTime.now(),
                    );
                    service.updateProduto(up);
                  } catch (_) {}
                }
                setState(() { _selecionados.clear(); _modoSelecao = false; });
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Operação concluída com sucesso!'), backgroundColor: Colors.green));
              },
              style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
              child: const Text('ATUALIZAR TUDO', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSecaoBulk(String titulo, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(titulo, style: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 12, letterSpacing: 1.2)),
        ),
        ...children,
        const SizedBox(height: 16),
      ],
    );
  }


  void _mostrarQuickListEdit(BuildContext context, DataService service) {
    // Pegar os produtos selecionados
    final selecionados = service.produtos
        .where((p) => _selecionados.contains(p.id))
        .toList();

    // Ordenar por código para facilitar
    selecionados.sort((a, b) {
      final numA = int.tryParse(a.codigo?.replaceAll(RegExp(r'[^0-9]'), '') ?? '0') ?? 0;
      final numB = int.tryParse(b.codigo?.replaceAll(RegExp(r'[^0-9]'), '') ?? '0') ?? 0;
      return numA.compareTo(numB);
    });

    // Mapa para controlar as edições locais antes de salvar
    final Map<String, Produto> edicoes = {
      for (var p in selecionados) p.id: p
    };

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDs) => Dialog.fullscreen(
          backgroundColor: const Color(0xFF0F0F1E),
          child: Scaffold(
            backgroundColor: const Color(0xFF0F0F1E),
            appBar: AppBar(
              backgroundColor: const Color(0xFF1E1E2E),
              title: Text('Edição Rápida de Lista (${selecionados.length})'),
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.save),
                    label: const Text('SALVAR TUDO'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blueAccent,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () async {
                      // Mostrar loading
                      showDialog(
                        context: context,
                        barrierDismissible: false,
                        builder: (context) => const Center(child: CircularProgressIndicator()),
                      );

                      try {
                        for (var p in edicoes.values) {
                          await service.updateProduto(p);
                        }
                        
                        if (context.mounted) {
                          Navigator.pop(context); // Feedback do loading
                          Navigator.pop(context); // Fechar Edição Rápida
                          
                          setState(() {
                            _selecionados.clear();
                            _modoSelecao = false;
                          });

                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('✅ Todos os produtos foram atualizados!'),
                              backgroundColor: Colors.green,
                            ),
                          );
                        }
                      } catch (e) {
                         if (context.mounted) {
                          Navigator.pop(context); // Feedback do loading
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('❌ Erro ao salvar: $e'), backgroundColor: Colors.red),
                          );
                        }
                      }
                    },
                  ),
                ),
              ],
            ),
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF1E1E2E),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white.withOpacity(0.05)),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columnSpacing: 24,
                    headingTextStyle: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold),
                    dataTextStyle: const TextStyle(color: Colors.white70),
                    columns: [
                      const DataColumn(label: Text('Cod')),
                      const DataColumn(label: Text('Nome do Produto')),
                      const DataColumn(label: Text('Preço (R\$)')),
                      if (_podeVerCusto(context)) const DataColumn(label: Text('Custo (R\$)')),
                      const DataColumn(label: Text('Estoque')),
                      const DataColumn(label: Text('Grupo')),
                    ],
                    rows: selecionados.map((p) {
                      final atual = edicoes[p.id]!;
                      final podeVerCusto = _podeVerCusto(context);
                      
                      return DataRow(
                        cells: [
                          DataCell(Text(p.codigo?.replaceAll('COD-', '') ?? '-', style: const TextStyle(fontSize: 12))),
                          DataCell(
                            SizedBox(
                              width: 250,
                              child: TextFormField(
                                initialValue: atual.nome,
                                style: const TextStyle(fontSize: 13, color: Colors.white),
                                decoration: const InputDecoration(border: InputBorder.none, isDense: true),
                                onChanged: (v) => edicoes[p.id] = edicoes[p.id]!.copyWith(nome: v),
                              ),
                            ),
                          ),
                          DataCell(
                            SizedBox(
                              width: 80,
                              child: TextFormField(
                                initialValue: atual.preco.toStringAsFixed(2),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                style: const TextStyle(
                                  fontSize: 13, 
                                  color: Colors.greenAccent,
                                  fontWeight: FontWeight.bold,
                                  shadows: [
                                    Shadow(color: Colors.greenAccent, blurRadius: 8),
                                  ],
                                ),
                                decoration: const InputDecoration(border: InputBorder.none, isDense: true),
                                onChanged: (v) => edicoes[p.id] = edicoes[p.id]!.copyWith(preco: double.tryParse(v.replaceAll(',', '.')) ?? atual.preco),
                              ),
                            ),
                          ),
                          if (podeVerCusto)
                            DataCell(
                              SizedBox(
                                width: 80,
                                child: TextFormField(
                                  initialValue: (atual.precoCusto ?? 0).toStringAsFixed(2),
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  style: const TextStyle(fontSize: 13, color: Colors.orangeAccent),
                                  decoration: const InputDecoration(border: InputBorder.none, isDense: true),
                                  onChanged: (v) => edicoes[p.id] = edicoes[p.id]!.copyWith(precoCusto: double.tryParse(v.replaceAll(',', '.')) ?? atual.precoCusto),
                                ),
                              ),
                            ),
                          DataCell(
                            SizedBox(
                              width: 60,
                              child: TextFormField(
                                initialValue: atual.estoque.toString(),
                                keyboardType: TextInputType.number,
                                style: const TextStyle(fontSize: 13, color: Colors.blueAccent),
                                decoration: const InputDecoration(border: InputBorder.none, isDense: true),
                                onChanged: (v) => edicoes[p.id] = edicoes[p.id]!.copyWith(estoque: double.tryParse(v.replaceAll(',', '.')) ?? atual.estoque),
                              ),
                            ),
                          ),
                          DataCell(
                            SizedBox(
                              width: 120,
                              child: TextFormField(
                                initialValue: atual.grupo,
                                style: const TextStyle(fontSize: 13, color: Colors.purpleAccent),
                                decoration: const InputDecoration(border: InputBorder.none, isDense: true),
                                onChanged: (v) => edicoes[p.id] = edicoes[p.id]!.copyWith(grupo: v),
                              ),
                            ),
                          ),
                        ],
                      );
                    }).toList(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCampoBulk(String label, TextEditingController ctrl, bool ativo, Function(bool?) onToggle, {TextInputType? kType}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Checkbox(value: ativo, onChanged: onToggle, activeColor: Colors.blueAccent, side: const BorderSide(color: Colors.white24)),
          Expanded(
            child: TextField(
              controller: ctrl,
              enabled: ativo,
              keyboardType: kType,
              style: TextStyle(color: ativo ? Colors.white : Colors.white24, fontSize: 13),
              decoration: InputDecoration(
                labelText: label,
                labelStyle: TextStyle(color: ativo ? Colors.white70 : Colors.white24, fontSize: 12),
                filled: true,
                fillColor: Colors.white.withOpacity(0.03),
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCampoAutocompleteBulk(String label, TextEditingController ctrl, List<String> sugestoes, bool ativo, Function(bool?) onToggle) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Checkbox(value: ativo, onChanged: onToggle, activeColor: Colors.blueAccent, side: const BorderSide(color: Colors.white24)),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => Autocomplete<String>(
                optionsBuilder: (textEditingValue) {
                  if (textEditingValue.text.isEmpty) return sugestoes;
                  return sugestoes.where((s) => s.toLowerCase().contains(textEditingValue.text.toLowerCase()));
                },
                onSelected: (val) => ctrl.text = val,
                fieldViewBuilder: (ctx, tEc, fN, onFieldSubmitted) {
                   if (tEc.text.isEmpty && ctrl.text.isNotEmpty) tEc.text = ctrl.text;
                   return TextField(
                     controller: tEc,
                     focusNode: fN,
                     enabled: ativo,
                     style: TextStyle(color: ativo ? Colors.white : Colors.white24, fontSize: 13),
                     decoration: InputDecoration(
                       labelText: label,
                       hintText: 'Digite ou selecione...',
                       labelStyle: TextStyle(color: ativo ? Colors.white70 : Colors.white24, fontSize: 12),
                       filled: true,
                       fillColor: Colors.white.withOpacity(0.03),
                       isDense: true,
                       border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                     ),
                     onChanged: (v) => ctrl.text = v,
                   );
                },
                optionsViewBuilder: (ctx, onSelected, options) {
                  return Align(
                    alignment: Alignment.topLeft,
                    child: Material(
                      elevation: 4,
                      color: const Color(0xFF1E1E2E),
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        width: constraints.maxWidth,
                        constraints: const BoxConstraints(maxHeight: 200),
                        child: ListView.builder(
                          padding: EdgeInsets.zero,
                          shrinkWrap: true,
                          itemCount: options.length,
                          itemBuilder: (ctx, i) => ListTile(
                            title: Text(options.elementAt(i), style: const TextStyle(color: Colors.white, fontSize: 13)),
                            onTap: () => onSelected(options.elementAt(i)),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSwitchBulk(String label, bool valor, bool ativo, Function(bool?) onToggle, Function(bool) onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Checkbox(value: ativo, onChanged: onToggle, activeColor: Colors.blueAccent, side: const BorderSide(color: Colors.white24)),
          Expanded(
            child: Opacity(
              opacity: ativo ? 1.0 : 0.3,
              child: SwitchListTile(
                title: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                value: valor,
                onChanged: ativo ? onChanged : null,
                activeColor: Colors.blueAccent,
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showSyncDiagnostics(BuildContext context, DataService service) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A2E),
        title: const Row(
          children: [
            Icon(Icons.analytics_outlined, color: Colors.blueAccent),
            SizedBox(width: 12),
            Text('Diagnóstico de Catálogo', style: TextStyle(color: Colors.white)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildDiagRow('Empresa Atual:', service.currentEmpresaId ?? 'Nenhuma'),
            _buildDiagRow('Total em Memória:', '${service.produtos.length} itens'),
            _buildDiagRow('Firebase Habilitado:', service.firebaseHabilitado ? 'Sim' : 'Não'),
            if (service.ultimoErroSync != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Erro: ${service.ultimoErroSync}', style: const TextStyle(color: Colors.redAccent, fontSize: 11)),
              ),
            const Divider(color: Colors.white10, height: 24),
            const Text('Ações Disponíveis:', style: TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.cloud_download, size: 18),
                label: const Text('FORÇAR RECARGA DA NUVEM'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent.withOpacity(0.2), foregroundColor: Colors.blueAccent),
                onPressed: () async {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Sincronizando com Firebase...')));
                  await service.recarregarTudoDoFirebase();
                },
              ),
            ),
            if (!service.firebaseHabilitado) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.cloud_queue, size: 18),
                  label: const Text('REATIVAR NUVEM (FIREBASE)'),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.green.withOpacity(0.2), foregroundColor: Colors.green),
                  onPressed: () {
                    Navigator.pop(context);
                    service.reativarFirebase();
                  },
                ),
              ),
            ],
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.cloud_upload, size: 18),
                label: const Text('FORÇAR UPLOAD TOTAL (MEMÓRIA -> NUVEM)'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange.withOpacity(0.2), foregroundColor: Colors.orange),
                onPressed: () async {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Enviando dados para a nuvem em lotes...')));
                  await service.addProdutosLote(service.produtos);
                },
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.storage_rounded, size: 18),
                label: const Text('RECARREGAR DADOS LOCAIS'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.white.withOpacity(0.05), foregroundColor: Colors.white),
                onPressed: () async {
                  // O messenger é pego ANTES do pop: depois de fechar o diálogo
                  // este contexto sai da árvore.
                  final messenger = ScaffoldMessenger.of(context);
                  Navigator.pop(context);
                  // `definirEmpresaAtual` com a MESMA empresa saía na hora e não
                  // relia nada (o botão parecia morto). Agora a releitura do
                  // banco local acontece de verdade e o resultado é informado.
                  final (produtos, aviso) =
                      await service.recarregarDoBancoLocal();
                  messenger.showSnackBar(SnackBar(
                    content: Text(aviso == null
                        ? '✅ Banco local relido: $produtos produtos.'
                        : '⚠️ $aviso'),
                    backgroundColor:
                        aviso == null ? Colors.green : Colors.orange,
                    duration: const Duration(seconds: 8),
                  ));
                },
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('FECHAR')),
        ],
      ),
    );
  }

  Widget _buildDiagRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
          Text(value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
        ],
      ),
    );
  }
}

/// Lista de escolha dos produtos a etiquetar, com seleção múltipla.
///
/// Devolve a lista marcada; o chamador abre o editor em modo lote quando há
/// mais de um produto.
class _SeletorProdutoEtiqueta extends StatefulWidget {
  final List<Produto> produtos;

  const _SeletorProdutoEtiqueta({required this.produtos});

  @override
  State<_SeletorProdutoEtiqueta> createState() =>
      _SeletorProdutoEtiquetaState();
}

class _SeletorProdutoEtiquetaState extends State<_SeletorProdutoEtiqueta> {
  final _buscaController = TextEditingController();
  String _termo = '';

  /// Ids dos produtos marcados para imprimir.
  final Set<String> _marcados = {};

  @override
  void dispose() {
    _buscaController.dispose();
    super.dispose();
  }

  List<Produto> get _filtrados {
    if (_termo.trim().isEmpty) return widget.produtos;
    // Mesma busca do PDV: várias palavras em qualquer ordem, sem acento e
    // aceitando pedaço de palavra ("magnus cat" acha "MAGNUS GATOS ...").
    final termos = BuscaProdutos.termos(_termo);
    if (termos.isEmpty) return widget.produtos;
    final consulta = BuscaProdutos.normalizar(_termo);
    return widget.produtos
        .where((p) => BuscaProdutos.pontuar(p, termos, consulta) > 0)
        .toList();
  }

  /// Marcados na ordem da lista original, para a impressão sair previsível.
  List<Produto> get _selecionados => widget.produtos
      .where((p) => _marcados.contains(p.id))
      .toList();

  bool get _todosMarcados =>
      widget.produtos.isNotEmpty &&
      _marcados.length == widget.produtos.length;

  void _alternar(Produto produto) {
    setState(() {
      if (!_marcados.remove(produto.id)) _marcados.add(produto.id);
    });
  }

  void _alternarTodos() {
    setState(() {
      if (_todosMarcados) {
        _marcados.clear();
      } else {
        _marcados.addAll(widget.produtos.map((p) => p.id));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final formatoMoeda =
        NumberFormat.currency(locale: 'pt_BR', symbol: r'R$');
    final itens = _filtrados;
    final total = _selecionados.length;

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.75,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Quais produtos imprimir?',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: widget.produtos.isEmpty ? null : _alternarTodos,
                  icon: Icon(
                    _todosMarcados ? Icons.deselect : Icons.select_all,
                    size: 18,
                    color: Colors.greenAccent,
                  ),
                  label: Text(
                    _todosMarcados ? 'Limpar' : 'Todos',
                    style: const TextStyle(
                      color: Colors.greenAccent,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _buscaController,
              autofocus: true,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                hintText: 'Buscar por nome, código ou código de barras',
                hintStyle: TextStyle(color: Colors.white38),
                prefixIcon: Icon(Icons.search, color: Colors.white38),
                filled: true,
                fillColor: Colors.white10,
                border: OutlineInputBorder(borderSide: BorderSide.none),
              ),
              onChanged: (v) => setState(() => _termo = v),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: itens.isEmpty
                ? const Center(
                    child: Text(
                      'Nenhum produto encontrado',
                      style: TextStyle(color: Colors.white54),
                    ),
                  )
                : ListView.builder(
                    itemCount: itens.length,
                    itemBuilder: (context, index) {
                      final produto = itens[index];
                      final codigos = [produto.codigo ?? '', produto.codigoBarras ?? '']
                          .where((e) => e.trim().isNotEmpty)
                          .join(' • ');
                      final marcado = _marcados.contains(produto.id);
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          marcado
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                          color:
                              marcado ? Colors.greenAccent : Colors.white38,
                          size: 20,
                        ),
                        title: Text(
                          produto.nome,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                        ),
                        subtitle: codigos.isEmpty
                            ? null
                            : Text(
                                codigos,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 11,
                                ),
                              ),
                        trailing: Text(
                          formatoMoeda.format(produto.precoAtual),
                          style: const TextStyle(
                            color: Colors.greenAccent,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onTap: () => _alternar(produto),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: total == 0
                      ? null
                      : () => Navigator.pop(context, _selecionados),
                  icon: const Icon(Icons.print_rounded),
                  label: Text(
                    total == 0
                        ? 'Marque ao menos um produto'
                        : total == 1
                            ? 'IMPRIMIR 1 ETIQUETA'
                            : 'IMPRIMIR $total PRODUTOS',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.greenAccent,
                    foregroundColor: Colors.black87,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Ação da barra superior da tela de Produtos.
///
/// No desktop vira um ícone com tooltip; no celular entra no menu "⋮" com
/// rótulo, para o topo caber na largura da tela.
class _AcaoProdutos {
  const _AcaoProdutos({
    required this.rotulo,
    required this.icone,
    required this.onPressed,
    this.cor,
    this.permissao,
    this.contador,
    this.corContador,
    this.contadorExtra,
    this.corContadorExtra,
  });

  final String rotulo;
  final IconData icone;
  final VoidCallback onPressed;
  final Color? cor;
  final TipoPermissao? permissao;
  final int? contador;
  final Color? corContador;
  final int? contadorExtra;
  final Color? corContadorExtra;
}


/// Quantidade curta para os badges: 5 em vez de 5.0, 1.5 vira 1.50.
String _quantidadeCompacta(double valor) {
  if (valor % 1 == 0) return valor.toInt().toString();
  return valor.toStringAsFixed(2);
}
