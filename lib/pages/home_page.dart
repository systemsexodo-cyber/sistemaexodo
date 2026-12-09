import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'dart:io' show Platform;
import 'package:provider/provider.dart';
import 'package:sistema_exodo_novo/widgets/exodo_logo.dart';
import 'package:sistema_exodo_novo/theme.dart';
import 'package:sistema_exodo_novo/clientes_page.dart';
import 'package:sistema_exodo_novo/services/auth_service.dart';
import 'package:sistema_exodo_novo/pages/login_page.dart';
import 'package:sistema_exodo_novo/pages/configuracao_lan_page.dart';
import 'package:sistema_exodo_novo/pages/configuracao_servidor_page.dart';
import 'package:sistema_exodo_novo/services/config_servidor_mobile.dart';
import 'package:sistema_exodo_novo/widgets/permission_widget.dart';
import 'package:sistema_exodo_novo/models/permissao.dart';
import 'package:sistema_exodo_novo/widgets/tela_access_widget.dart';
import 'package:sistema_exodo_novo/models/tela_sistema.dart';
import 'produtos_page.dart';
import 'servicos_page.dart';
import 'cadastro_perfis_tributarios_page.dart';
import 'cadastro_departamentos_page.dart';
import 'estoques_page.dart';

import 'pedidos_page.dart';
import 'venda_direta_page.dart';
import 'entrada_mercadorias_page.dart';
import 'pedidos_compra_page.dart';
import 'contas_pagar_page.dart';
import 'contas_receber_page.dart';
import 'agenda_contas_page.dart';
import 'dashboard_page.dart';
import 'gerenciar_permissoes_page.dart';
import 'cozinha_bar_page.dart';
import 'monitor_producao_page.dart';
import 'cozinha_mesas_funcionario_page.dart';
import 'gerenciar_links_vendedores_page.dart';
import 'vendedor_dashboard_page.dart';
import 'package:sistema_exodo_novo/services/app_update_service.dart';
import 'package:sistema_exodo_novo/services/fila_impressao_service.dart';
import 'package:sistema_exodo_novo/widgets/novidades_versao_dialog.dart';
import 'funcionarios_page.dart';
import 'personalizar_loja_page.dart';
import 'gerenciar_imagens_page.dart';
import 'agenda_servicos_page.dart';
import 'caixa_page.dart';
import 'comissoes_page.dart';
import 'entregas_page.dart';
import 'empresas_page.dart';
import 'conferencia_local_nuvem_page.dart';
import 'selecionar_empresa_page.dart';
import 'taxas_entrega_page.dart';
import 'historico_vendas_page.dart';
import 'historico_operacoes_page.dart';
import 'gerenciar_usuarios_page.dart';
import 'trocas_devolucoes_page.dart';
import 'configuracoes_agenda_page.dart';
import 'whatsapp_gerenciamento_page.dart';
import 'integracoes_page.dart';
import '../services/data_service.dart';
import '../services/theme_service.dart';
import '../widgets/sync_status_widget.dart';
import '../utils/mobile_ux.dart';
import '../widgets/exodo_loading.dart';
import '../widgets/caixa_identidade_dialog.dart';
import '../utils/identidade_caixa.dart';
import 'adicionar_empresa_page.dart';
import '../services/fiscal_automation_service.dart';
import '../services/bridge_manager_service.dart';
import '../services/sincronizador_manager_service.dart';
import 'motoristas_page.dart';
import 'romaneios_page.dart';
import 'nfe_page.dart';
import 'central_nuvem_page.dart';
import 'bloqueio_mensalidade_page.dart';
import '../models/empresa.dart';
// Import condicional para Web
import 'html_helper_stub.dart'
    if (dart.library.html) 'html_helper_web.dart'
    as html_helper;

class HomePage extends StatefulWidget {
  final String? initialPage;
  const HomePage({super.key, this.initialPage});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final PageController _pageController = PageController();
  int _currentPage = 0;
  List<String>? _customOrder;
  // Modo "Personalizar layout": libera arrastar/soltar os botões da Home.
  bool _editandoLayout = false;
  bool? _wasOffline;

  /// Largura (lógica) abaixo da qual a tela é tratada como "celular".
  /// A partir daqui os botões ficam maiores, as ações do topo migram para o
  /// menu "⋮" e aparece a barra de navegação inferior.
  static const double _larguraCelular = kLarguraCelular;

  /// True quando a tela é estreita (celular em retrato).
  bool _ehCelular(BuildContext context) =>
      MediaQuery.sizeOf(context).width < _larguraCelular;

  // Lista mestre de itens do menu (conforme estão hoje no grid)
  late final List<Map<String, dynamic>> _menuItems;

  void _inicializarMenu() {
    _menuItems = [
      {
        'id': 'pdv',
        'title': 'PDV',
        'subtitle': 'Ponto de Venda',
        'icon': Icons.point_of_sale,
        'color': const Color(0xFF00BCD4),
        'tela': TelaSistema.pdv,
        'permissao': TipoPermissao.vendasVisualizar,
        'page': (BuildContext context) => VendaDiretaPage(),
      },
      {
        'id': 'pedidos',
        'title': 'Pedidos',
        'subtitle': 'Central de Pedidos',
        'icon': Icons.receipt_long,
        'color': const Color(0xFF9C27B0),
        'tela': TelaSistema.pedidos,
        'page': (BuildContext context) => const PedidosPage(),
      },
      {
        'id': 'clientes',
        'title': 'Clientes',
        'icon': Icons.person,
        'color': const Color(0xFF2196F3),
        'tela': TelaSistema.clientes,
        'permissao': TipoPermissao.clientesVisualizar,
        'page': (BuildContext context) => const ClientesPage(),
      },
      {
        'id': 'produtos',
        'title': 'Produtos',
        'icon': Icons.shopping_bag,
        'color': const Color(0xFF4CAF50),
        'tela': TelaSistema.produtos,
        'permissao': TipoPermissao.produtosVisualizar,
        'page': (BuildContext context) => ProdutosPage(),
      },
      {
        'id': 'estoques',
        'title': 'Estoques',
        'subtitle': 'Loja, Depósito e transferências',
        'icon': Icons.warehouse_outlined,
        'color': Colors.tealAccent,
        'tela': TelaSistema
            .produtos, // reutiliza permissão de produtos por simplicidade
        'page': (BuildContext context) => const EstoquesPage(),
      },
      {
        'id': 'impostos',
        'title': 'Impostos',
        'subtitle': 'Perfis Tributários',
        'icon': Icons.gavel,
        'color': Colors.amberAccent,
        'tela': TelaSistema
            .produtos, // reutiliza permissão de produtos por simplicidade
        'page': (BuildContext context) => const CadastroPerfisTributariosPage(),
      },
      {
        'id': 'departamentos',
        'title': 'Departamentos',
        'subtitle': 'Cozinha, Bar e outros',
        'icon': Icons.food_bank_outlined,
        'color': Colors.orangeAccent,
        'tela': TelaSistema.cozinhaBar,
        'page': (BuildContext context) => const CadastroDepartamentosPage(),
      },
      {
        'id': 'servicos',
        'title': 'Serviços',
        'icon': Icons.build,
        'color': const Color(0xFFFF9800),
        'tela': TelaSistema.servicos,
        'page': (BuildContext context) => ServicosPage(),
      },
      {
        'id': 'funcionarios',
        'title': 'Funcionários',
        'subtitle': 'Vendedores',
        'icon': Icons.people,
        'color': const Color(0xFF607D8B),
        'tela': TelaSistema.funcionarios,
        'page': (BuildContext context) => const FuncionariosPage(),
      },
      {
        'id': 'entrada',
        'title': 'Entrada',
        'subtitle': 'Mercadorias',
        'icon': Icons.inventory,
        'color': const Color(0xFFE91E63),
        'tela': TelaSistema.entradaMercadorias,
        'page': (BuildContext context) => const EntradaMercadoriasPage(),
      },
      {
        'id': 'pedidos_compra',
        'title': 'Pedidos de Compra',
        'subtitle': 'Compras e recebimentos',
        'icon': Icons.shopping_cart_checkout,
        'color': const Color(0xFF00897B),
        'tela': TelaSistema.estoque,
        'page': (BuildContext context) => const PedidosCompraPage(),
      },
      {
        'id': 'caixa',
        'title': 'Fluxo de Caixa',
        'subtitle': 'Entradas e Saídas',
        'icon': Icons.account_balance_wallet,
        'color': const Color(0xFF4DB6AC),
        'tela': TelaSistema.caixa,
        'permissao': TipoPermissao.caixaVerFluxoCaixa,
        'page': (BuildContext context) => const CaixaPage(),
      },
      {
        'id': 'entregas',
        'title': 'Entregas',
        'subtitle': 'Despachos Individuais',
        'icon': Icons.local_shipping_outlined,
        'color': const Color(0xFF3F51B5),
        'page': (BuildContext context) => const EntregasPage(),
      },
      {
        'id': 'romaneios',
        'title': 'Romaneios',
        'subtitle': 'Rotas de Entrega',
        'icon': Icons.map_outlined,
        'color': const Color(0xFF009688),
        'page': (BuildContext context) => const RomaneiosPage(),
      },
      {
        'id': 'contas_pagar',
        'title': 'Contas a Pagar',
        'subtitle': 'Despesas',
        'icon': Icons.payment,
        'color': const Color(0xFFD32F2F),
        'tela': TelaSistema.contasPagar,
        'page': (BuildContext context) => const ContasPagarPage(),
      },
      {
        'id': 'contas_receber',
        'title': 'Contas a Receber',
        'subtitle': 'Recebíveis',
        'icon': Icons.move_to_inbox,
        'color': const Color(0xFF2E7D32),
        'tela': TelaSistema.contasReceber,
        'page': (BuildContext context) => const ContasReceberPage(),
      },
      {
        'id': 'agenda_contas',
        'title': 'Agenda',
        'subtitle': 'Contas Semanais',
        'icon': Icons.calendar_today,
        'color': const Color(0xFF1976D2),
        'tela': TelaSistema.agendaContas,
        'page': (BuildContext context) => const AgendaContasPage(),
      },
      {
        'id': 'cozinha',
        // Sem trava de tela/permissão de propósito: é o MESMO atalho que a barra
        // do PDV já oferece ("Cozinha / Preparos"). Com as travas, a empresa
        // sem a tela 'cozinha_bar' na licença (ou usuário sem cozinha.visualizar)
        // ficava sem o botão na Home, embora o PDV abrisse a tela normalmente.
        'title': 'Cozinha / Preparos',
        'subtitle': 'Cozinha e Bar',
        'icon': Icons.restaurant,
        'color': const Color(0xFFFF5722),
        'page': (BuildContext context) => const CozinhaBarPage(),
      },
      {
        'id': 'monitor_producao',
        'title': 'Monitor de Produção',
        'subtitle': 'Vias que não saíram',
        'icon': Icons.print_outlined,
        'color': const Color(0xFFB71C1C),
        'tela': TelaSistema.cozinhaBar,
        'permissao': TipoPermissao.cozinhaVisualizar,
        'page': (BuildContext context) => const MonitorProducaoPage(),
      },
      {
        'id': 'mesas',
        'title': 'Mesas/Comandas',
        'subtitle': 'Gerenciamento',
        'icon': Icons.table_restaurant,
        'color': const Color(0xFFFF9800),
        'tela': TelaSistema.mesas,
        'permissao': TipoPermissao.cozinhaFuncionario,
        'page': (BuildContext context) => CozinhaMesasFuncionarioPage(),
      },
      {
        'id': 'personalizar',
        'title': 'Personalizar',
        'subtitle': 'Loja Online',
        'icon': Icons.palette,
        'color': const Color(0xFFFF6B6B),
        'tela': TelaSistema.personalizarLoja,
        'page': (BuildContext context) => const PersonalizarLojaPage(),
      },
      {
        'id': 'whatsapp',
        'title': 'WhatsApp',
        'subtitle': 'Automação',
        'icon': Icons.chat_bubble_outline,
        'color': const Color(0xFF25D366),
        'page': (BuildContext context) => const WhatsAppGerenciamentoPage(),
      },
      {
        'id': 'integracoes',
        'title': 'Integrações',
        'subtitle': 'iFood em breve',
        'icon': Icons.extension_outlined,
        'color': const Color(0xFFEA1D2C),
        'page': (BuildContext context) => const IntegracoesPage(),
      },
      {
        'id': 'nfe',
        'title': 'Emissor NF-e',
        'subtitle': 'Modelo 55',
        'icon': Icons.description_outlined,
        'color': Colors.blueAccent,
        'page': (BuildContext context) => const NfePage(),
      },
      // A Central administrativa existe somente na versão web do portal.
      // Não deve aparecer no aplicativo instalado nas lojas.
      if (kIsWeb)
        {
          'id': 'central_nuvem',
          'title': 'Central da Nuvem',
          'subtitle': 'Monitoramento e recuperação automática',
          'icon': Icons.cloud_sync_rounded,
          'color': const Color(0xFFFFA726),
          'adminOnly': true,
          'page': (BuildContext context) => const CentralNuvemPage(),
        },
    ];
  }

  /// Chave onde a ordem personalizada dos botões da Home fica salva.
  static const String _chaveOrdemBotoes = 'home_button_order';

  /// Lê a ordem personalizada dos botões salva NESTE computador.
  ///
  /// Usa `salvar`/`carregar` (configuração genérica) e não `carregarLista`:
  /// `carregarLista` procura nas tabelas de DADOS (produtos, clientes...) e
  /// nunca encontraria esta configuração — no Desktop a ordem nunca voltava.
  Future<void> _carregarOrdem() async {
    final dataService = Provider.of<DataService>(context, listen: false);
    final savedOrder = await dataService.storage.carregar(_chaveOrdemBotoes);
    if (!mounted) return;
    if (savedOrder is List && savedOrder.isNotEmpty) {
      setState(() {
        _customOrder = savedOrder.map((e) => e.toString()).toList();
      });
    }
  }

  Future<void> _salvarOrdem() async {
    final dataService = Provider.of<DataService>(context, listen: false);
    // Sem ordem personalizada: apaga o que estava salvo para voltar ao padrão.
    if (_customOrder == null || _customOrder!.isEmpty) {
      await dataService.storage.remover(_chaveOrdemBotoes);
      return;
    }
    await dataService.storage.salvar(_chaveOrdemBotoes, _customOrder);
  }

  /// Aplica a ordem personalizada sobre a lista mestre, SEM alterar `_menuItems`.
  /// Botões novos (que ainda não estavam salvos) entram no fim.
  List<Map<String, dynamic>> get _orderedMenuItems {
    final ordered = <Map<String, dynamic>>[];
    if (_customOrder != null) {
      for (final id in _customOrder!) {
        if (ordered.any((i) => i['id'] == id)) continue;
        for (final item in _menuItems) {
          if (item['id'] == id) {
            ordered.add(item);
            break;
          }
        }
      }
    }
    for (final item in _menuItems) {
      if (!ordered.any((i) => i['id'] == item['id'])) {
        ordered.add(item);
      }
    }
    final usuario = Provider.of<AuthService>(
      context,
      listen: false,
    ).usuarioAtual;
    final podeAdministrarNuvem =
        usuario?.isMaster == true || usuario?.email.toLowerCase() == 'user';
    return ordered
        .where((item) => item['adminOnly'] != true || podeAdministrarNuvem)
        .toList();
  }

  /// Move um botão de [fromIndex] para [toIndex] e salva a nova ordem.
  void _reordenar(int fromIndex, int toIndex) {
    final items = _orderedMenuItems;
    if (fromIndex == toIndex) return;
    if (fromIndex < 0 || fromIndex >= items.length) return;
    if (toIndex < 0 || toIndex >= items.length) return;
    setState(() {
      final movido = items.removeAt(fromIndex);
      items.insert(toIndex, movido);
      _customOrder = items.map((i) => i['id'] as String).toList();
    });
    _salvarOrdem();
  }

  /// Volta o menu para a ordem original de fábrica.
  void _resetarOrdem() {
    setState(() => _customOrder = null);
    _salvarOrdem();
  }

  void _alternarModoLayout() {
    setState(() => _editandoLayout = !_editandoLayout);
  }

  void _fazerHardRefresh(BuildContext context) {
    if (kIsWeb) {
      // Mostrar diálogo de confirmação
      showDialog(
        context: context,
        builder: (BuildContext context) {
          return AlertDialog(
            backgroundColor: const Color(0xFF1E1E2E),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: const Row(
              children: [
                Icon(Icons.refresh, color: Colors.blueAccent),
                SizedBox(width: 12),
                Text('Hard Refresh', style: TextStyle(color: Colors.white)),
              ],
            ),
            content: const Text(
              'Isso irá recarregar a página e limpar o cache do navegador. Deseja continuar?',
              style: TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text(
                  'Cancelar',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  // Fazer hard refresh usando JavaScript
                  html_helper.fazerHardRefresh();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blueAccent,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Recarregar'),
              ),
            ],
          );
        },
      );
    } else {
      // Se não for Web, apenas mostra mensagem
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hard Refresh disponível apenas no navegador'),
          backgroundColor: Colors.orange,
        ),
      );
    }
  }

  Future<void> _fazerLogout(BuildContext context) async {
    final authService = Provider.of<AuthService>(context, listen: false);

    // Mostrar diálogo de confirmação
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Confirmar Saída'),
          content: const Text('Deseja realmente sair do sistema?'),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              child: const Text('Sair'),
            ),
          ],
        );
      },
    );

    if (confirmar == true) {
      await authService.logout();

      if (context.mounted) {
        // Redirecionamento forçado e absoluto limpando todo o histórico
        Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
          MaterialPageRoute(builder: (context) => const LoginPage()),
          (Route<dynamic> route) => false,
        );

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Você saiu do sistema. Até logo!'),
            backgroundColor: Colors.blue,
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  /// Botão "Voltar" do topo da Home.
  ///
  /// Voltar daqui sai da empresa e cai na SELEÇÃO DE EMPRESAS — ou seja, TROCAR
  /// DE EMPRESA. Essa ação é exclusiva do usuário MASTER (ou do usuário "user"),
  /// então para os demais o botão simplesmente não aparece na Home e eles não
  /// conseguem sair da empresa pelo topo da tela.
  ///
  /// No Dashboard (`_currentPage == 1`) o botão continua valendo para todos, mas
  /// apenas para retornar ao menu Home — essa navegação não troca de empresa.
  Widget? _buildBotaoVoltar(bool isMaster) {
    final estaNoDashboard = _currentPage == 1;
    if (!isMaster && !estaNoDashboard) return null;

    return IconButton(
      icon: const Icon(Icons.arrow_back),
      tooltip: isMaster ? 'Voltar e trocar de empresa' : 'Voltar ao menu',
      onPressed: () {
        if (estaNoDashboard) {
          _pageController.previousPage(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOut,
          );
          return;
        }
        if (!isMaster) return;

        // IMPORTANTE: entrar na empresa usa `pushReplacement` (ver
        // selecionar_empresa_page.dart), então a seleção de empresas SAI da pilha
        // e a Home fica como única rota. Com `maybePop()` não havia nada para
        // voltar e a seta parecia morta. Aqui navegamos de verdade para a seleção,
        // do mesmo jeito que a tela de bloqueio de mensalidade já faz.
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (context) => const SelecionarEmpresaPage(),
          ),
          (route) => false,
        );
      },
    );
  }

  /// Chip do NOME DESTE CAIXA no topo da Home.
  ///
  /// Três estados, numa cor cada:
  ///   * verde    — nome definido e nenhuma outra máquina o usa;
  ///   * âmbar    — sem nome: as vendas caem na sequência VND- compartilhada;
  ///   * vermelho — OUTRA máquina publicou o mesmo nome (pode repetir número).
  /// Em todos eles o toque abre a identificação do caixa.
  Widget _buildChipDoCaixa(DataService dataService) {
    final nome = dataService.nomeDoCaixa;
    final outras = dataService.caixasComMesmoNome;

    final Color cor;
    final IconData icone;
    final String rotulo;
    final String dica;

    if (nome.isEmpty) {
      cor = Colors.amber;
      icone = Icons.priority_high;
      rotulo = 'SEM CAIXA';
      dica =
          'Este computador ainda não tem nome de caixa: sem nome, dois PCs '
          'podem emitir o mesmo número de venda. Clique para nomear.';
    } else if (outras.isNotEmpty) {
      cor = Colors.redAccent;
      icone = Icons.error_outline;
      rotulo = 'CAIXA $nome (repetido)';
      dica =
          'O nome "$nome" também está em uso em '
          '${IdentidadeCaixa.listarMaquinas(outras)}. Dois caixas com o mesmo '
          'nome podem gerar número de venda repetido. Clique para trocar o nome '
          'deste computador.';
    } else {
      cor = Colors.greenAccent;
      icone = Icons.point_of_sale;
      rotulo = 'CAIXA $nome';
      dica =
          'Este computador é o caixa "$nome": as vendas saem numeradas como '
          '$nome-0001. Clique para alterar.';
    }

    return Flexible(
      child: Tooltip(
        message: dica,
        child: InkWell(
          onTap: () => mostrarDialogoIdentidadeDoCaixa(context, dataService),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            margin: const EdgeInsets.only(left: 8),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: cor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: cor.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icone, size: 12, color: cor),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    rotulo,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: cor,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dataService = Provider.of<DataService>(context);
    final authService = Provider.of<AuthService>(context);
    final usuarioLogado = authService.usuarioAtual;
    dataService.responsavelAtivo = usuarioLogado?.email ?? usuarioLogado?.nome;

    final empresaAtual = dataService.empresaAtual ?? authService.empresaAtual;
    final isMaster =
        usuarioLogado?.isMaster == true ||
        usuarioLogado?.email.toLowerCase() == 'user';

    // Layout de celular: telas estreitas ganham botões maiores, barra inferior
    // de navegação e as ações do topo recolhidas no menu "⋮".
    final bool ehCelular = _ehCelular(context);

    if (empresaAtual != null) {
      final motivo = empresaAtual.verificarMotivoBloqueio(
        ultimaValidacaoOnline: dataService.ultimaValidacaoOnline,
        ultimaDataExecucao: dataService.ultimaDataExecucao,
      );
      if (motivo != MotivoBloqueioEmpresa.nenhum &&
          !dataService.liberacaoProvisoriaAtiva) {
        return BloqueioMensalidadePage(
          configs: empresaAtual.configuracoes ?? {},
          motivoBloqueio: motivo,
        );
      }
    }

    // Carga inicial: segura o usuário só enquanto o BANCO LOCAL está sendo
    // lido. A nuvem não segura mais esta tela (espelho em segundo plano).
    if (dataService.sincronizandoInicial) {
      return ExodoLoading(
        mensagem: dataService.mensagemLoading,
        progresso: dataService.progressoLoading,
        segundosParaMostrarPular: 5,
        onPular: dataService.pularEsperaSincronizacaoInicial,
      );
    }

    return AppTheme.appBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        bottomNavigationBar: ehCelular ? _buildBottomNav(context) : null,
        appBar: AppBar(
          // Sem seta automática: o Flutter criaria uma sozinho porque a Home foi
          // empilhada por cima da seleção de empresas.
          automaticallyImplyLeading: false,
          leading: _buildBotaoVoltar(isMaster),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ExodoLogoCompact(fontSize: 28),
              const SizedBox(width: 8),
              if (!ehCelular && empresaAtual != null) ...[
                const SizedBox(width: 8),
                // FLEXIBLE: sem isto o chip da empresa (que tem largura própria,
                // até 280 px) não encolhe, e em janela estreita o Row do título
                // estoura — era o listrado amarelo/preto do topo, reportado no
                // log como "overflowed by 7.8 / 18 / 94 pixels on the right".
                Flexible(
                  child: Tooltip(
                    message: 'Clique para copiar o ID completo da empresa',
                    child: GestureDetector(
                      onTap: () async {
                        await Clipboard.setData(
                          ClipboardData(text: empresaAtual.id),
                        );
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('✅ ID copiado: ${empresaAtual.id}'),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                      },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 280),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.orangeAccent.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Colors.orangeAccent.withOpacity(0.25),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  '${empresaAtual.nomeExibicao} (…${empresaAtual.idFinal})',
                                  style: TextStyle(
                                    color: Colors.orangeAccent.withOpacity(0.9),
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.copy_rounded,
                                size: 12,
                                color: Colors.orangeAccent.withOpacity(0.8),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              // Nome DESTE caixa: no celular fica no menu overflow para não colidir
              // nem sobrepor o botão de voltar ou o logo na barra superior.
              if (!ehCelular) _buildChipDoCaixa(dataService),
            ],
          ), // Restaurado 'ê' conforme pedido
          centerTitle: !ehCelular,
          // Chip da VERSÃO: é um BOTÃO que abre o que mudou nesta versão.
          // Ele ficava no COMEÇO das ações e, em janela estreita, o Row de
          // ações é espremido até colidir com a seta de voltar (o "V1.0.62"
          // sobreposto no topo, reportado pelo usuário). Agora ele vem ABAIXO
          // da barra (appBar.bottom), alinhado à direita: continua sempre
          // visível no desktop e no celular, mas não colide com o voltar.
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(28),
            child: Padding(
              padding: const EdgeInsets.only(right: 12, bottom: 4),
              child: Align(
                alignment: Alignment.centerRight,
                child: Tooltip(
                  message: 'Clique para ver as atualizações desta versão',
                  child: InkWell(
                    onTap: _mostrarNovidadesDaVersao,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(8),
                        border:
                            Border.all(color: Colors.white.withOpacity(0.12)),
                      ),
                      child: Text(
                        'V${AppUpdateService.currentAppVersion}',
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.6),
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          actions: [
            const SyncStatusWidget(),

            // No celular as ações do topo não cabem: elas migram para o menu
            // "⋮" (ver _buildMobileOverflowMenu).
            if (ehCelular) _buildMobileOverflowMenu(context),

            // ========= BOTÕES DE TESTE (TEMPORÁRIOS) - APENAS USUÁRIO MASTER =========
            if (!ehCelular)
              Consumer<AuthService>(
                builder: (context, auth, _) {
                  final isMaster =
                      auth.usuarioAtual?.isMaster == true ||
                      auth.usuarioAtual?.email == 'user';
                  if (!isMaster) return const SizedBox.shrink();

                  // Rolagem horizontal: são vários botões e em janelas estreitas
                  // eles passam da largura disponível na barra.
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildCapsuleActionButton(
                          icon: Icons.delete_sweep,
                          label: 'Limpar Local',
                          color: Colors.redAccent,
                          tooltip:
                              'Apaga a base local DESTA empresa (a nuvem fica intacta)',
                          onTap: () async {
                            final dataService = Provider.of<DataService>(
                              context,
                              listen: false,
                            );
                            final messenger = ScaffoldMessenger.of(context);
                            // A empresa ABERTA nesta tela é o alvo da limpeza. Passamos o
                            // id e o nome daqui para o serviço conferir e limpar só ela.
                            final empresaAberta = dataService.empresaAtual;
                            final empresaNome =
                                empresaAberta?.nomeExibicao ?? 'empresa atual';

                            final confirmar = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: const Color(0xFF1E1E2E),
                                title: const Text(
                                  '🗑️ Limpar a base local?',
                                  style: TextStyle(color: Colors.white),
                                ),
                                content: Text(
                                  'Isso apaga do SEU COMPUTADOR os dados da empresa "$empresaNome" '
                                  '(produtos, clientes, pedidos, vendas, caixa...).\n\n'
                                  '✅ A NUVEM NÃO é afetada.\n\n'
                                  'Depois use "Puxar Nuvem" para baixar tudo de novo, limpo, da nuvem.\n\n'
                                  '⚠️ Dados criados aqui que ainda não foram sincronizados serão perdidos.',
                                  style: const TextStyle(color: Colors.white70),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text(
                                      'Cancelar',
                                      style: TextStyle(color: Colors.white54),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text(
                                      'Sim, Limpar Local',
                                      style: TextStyle(color: Colors.redAccent),
                                    ),
                                  ),
                                ],
                              ),
                            );
                            if (confirmar != true) return;

                            try {
                              final resultado = await dataService
                                  .resetLocalCacheOnly(
                                    empresaId: empresaAberta?.id,
                                    empresaNome: empresaAberta?.nomeExibicao,
                                  );
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(
                                    resultado.total == 0
                                        ? '🗑️ Nenhum registro local encontrado para "$empresaNome". '
                                              'Outras empresas: ${resultado.linhasDeOutrasEmpresas} registro(s) intactos. '
                                              'A nuvem ficou intacta.'
                                        : '🗑️ Local de "$empresaNome" limpo: ${resultado.total} registro(s) em '
                                              '${resultado.tabelas} tabela(s). Outras empresas: '
                                              '${resultado.linhasDeOutrasEmpresas} registro(s) intactos. '
                                              'A nuvem ficou intacta — agora use "Puxar Nuvem".',
                                  ),
                                ),
                              );
                            } catch (e) {
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text('❌ Erro ao limpar o local: $e'),
                                  backgroundColor: Colors.red,
                                ),
                              );
                            }
                          },
                        ),
                        _buildCapsuleActionButton(
                          icon: Icons.download_for_offline,
                          label: 'Puxar Nuvem',
                          color: Colors.greenAccent,
                          tooltip: 'TESTE: Puxar da Nuvem Agora',
                          onTap: () async {
                            final dataService = Provider.of<DataService>(
                              context,
                              listen: false,
                            );
                            final confirmar = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: const Color(0xFF1E1E2E),
                                title: const Text(
                                  '⬇️ Puxar Dados da Nuvem?',
                                  style: TextStyle(color: Colors.white),
                                ),
                                content: const Text(
                                  'Atenção! Isso vai apagar o cache local do seu computador para baixar uma versão limpa da nuvem.\n\n'
                                  '⚠️ Se você tiver dados criados offline (vendas, clientes, pedidos) que ainda não foram sincronizados para a nuvem, ELES SERÃO PERDIDOS.\n\n'
                                  'Certifique-se de estar conectado à internet antes de prosseguir.',
                                  style: TextStyle(color: Colors.white70),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text(
                                      'Cancelar',
                                      style: TextStyle(color: Colors.white54),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text(
                                      'Sim, Puxar',
                                      style: TextStyle(
                                        color: Colors.greenAccent,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );

                            if (confirmar == true) {
                              try {
                                await dataService.recarregarTudoDoSupabase();
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '✅ Dados puxados da nuvem! ${dataService.produtos.length} produtos, ${dataService.clientes.length} clientes.',
                                    ),
                                  ),
                                );
                              } catch (e) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '❌ Erro ao puxar da nuvem: $e',
                                    ),
                                  ),
                                );
                              }
                            }
                          },
                        ),
                        _buildCapsuleActionButton(
                          icon: Icons.fact_check_outlined,
                          label: 'Conferir',
                          color: Colors.lightBlueAccent,
                          tooltip:
                              'Conferir Local × Nuvem, empresa por empresa (só leitura)',
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) {
                                  final empresa = Provider.of<DataService>(
                                    context,
                                    listen: false,
                                  ).empresaAtual;
                                  return ConferenciaLocalNuvemPage(
                                    empresaAberta: empresa?.nomeExibicao,
                                    empresaAbertaId: empresa?.id,
                                  );
                                },
                              ),
                            );
                          },
                        ),
                        _buildCapsuleActionButton(
                          icon: Icons.lan_outlined,
                          label: 'Rede LAN',
                          color: Colors.tealAccent,
                          tooltip:
                              'Ligar os dois PCs da loja direto pela rede local '
                              '(funciona até sem internet). Configuração toda aqui.',
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const ConfiguracaoLanPage(),
                              ),
                            );
                          },
                        ),
                        if (ConfigServidorMobile.aplicavel)
                          _buildCapsuleActionButton(
                            icon: Icons.dns_outlined,
                            label: 'Servidor',
                            color: Colors.lightBlueAccent,
                            tooltip:
                                'Endereço do computador desta loja (IP e porta do '
                                'banco). Use quando trocar o PC ou o IP mudar.',
                            onTap: () async {
                              final mudou = await Navigator.push<bool>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) =>
                                      const ConfiguracaoServidorPage(),
                                ),
                              );
                              if (mudou == true && context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Endereço salvo. Se o sistema não conectar, '
                                      'feche e abra o app.',
                                    ),
                                  ),
                                );
                              }
                            },
                          ),
                        _buildCapsuleActionButton(
                          icon: Icons.medical_services,
                          label: 'Restaurar Nuvem',
                          color: Colors.cyanAccent,
                          tooltip: '🚑 RESTAURAR: Enviar dados locais → Nuvem',
                          onTap: () async {
                            final dataService = Provider.of<DataService>(
                              context,
                              listen: false,
                            );
                            final confirmar = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: const Color(0xFF1E1E2E),
                                title: const Text(
                                  '🚑 Restaurar Dados na Nuvem?',
                                  style: TextStyle(color: Colors.white),
                                ),
                                content: const Text(
                                  'Isso vai enviar os dados que estão no SEU COMPUTADOR para a nuvem.\n\nUse isso para recuperar dados apagados acidentalmente.',
                                  style: TextStyle(color: Colors.white70),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text(
                                      'Cancelar',
                                      style: TextStyle(color: Colors.white54),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text(
                                      'Sim, Restaurar',
                                      style: TextStyle(color: Colors.cyan),
                                    ),
                                  ),
                                ],
                              ),
                            );
                            if (confirmar == true) {
                              try {
                                await dataService.restaurarLocalParaNuvem();
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      '🚑 Dados restaurados na nuvem com sucesso!',
                                    ),
                                  ),
                                );
                              } catch (e) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('❌ Erro ao restaurar: $e'),
                                  ),
                                );
                              }
                            }
                          },
                        ),
                        _buildCapsuleActionButton(
                          icon: Icons.cloud_off,
                          label: 'Zerar Nuvem',
                          color: Colors.amberAccent,
                          tooltip: 'Zerar Nuvem desta Empresa (CUIDADO)',
                          onTap: () async {
                            final dataService = Provider.of<DataService>(
                              context,
                              listen: false,
                            );
                            // O id usado na exclusão é o da empresa que a tela
                            // está mostrando. Antes a tela mostrava
                            // `empresaAtual` e o serviço apagava com
                            // `_currentEmpresaId`: quando os dois divergiam, o
                            // catálogo de OUTRA empresa ia embora.
                            final empresa = dataService.empresaAtual;
                            if (empresa == null || empresa.id.trim().isEmpty) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    '⚠️ Nenhuma empresa aberta — nada foi apagado.',
                                  ),
                                ),
                              );
                              return;
                            }
                            final empresaNome = empresa.nomeExibicao;
                            final empresaId = empresa.id;

                            // Contar o que existe na nuvem APENAS para esta empresa (só leitura)
                            Map<String, int> contagens = {};
                            try {
                              contagens = await dataService
                                  .contarDadosDaEmpresa(empresaId);
                            } catch (_) {}

                            final tabelasComDados = contagens.entries
                                .where((e) => e.value > 0)
                                .toList();
                            final total = tabelasComDados.fold<int>(
                              0,
                              (soma, e) => soma + e.value,
                            );

                            // Mostrar diálogo de confirmação extra com nome e
                            // contagem. A confirmação é DIGITADA: apagar a nuvem
                            // de uma empresa não pode sair de um clique sem
                            // intenção (foi assim que o acidente aconteceu).
                            final confirmar = await showDialog<bool>(
                              context: context,
                              builder: (dialogContext) {
                                var liberado = false;
                                return StatefulBuilder(
                                  builder: (dialogContext, setDialogState) =>
                                      AlertDialog(
                                        backgroundColor: const Color(0xFF1E1E2E),
                                        title: const Text(
                                          '⚠️ APAGAR NUVEM?',
                                          style: TextStyle(color: Colors.white),
                                        ),
                                        content: SingleChildScrollView(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                'Isso vai apagar APENAS os dados da empresa "$empresaNome" no servidor. '
                                                'Os dados deste computador NÃO são apagados.',
                                                style: const TextStyle(
                                                  color: Colors.white70,
                                                ),
                                              ),
                                              const SizedBox(height: 12),
                                              if (tabelasComDados.isEmpty)
                                                const Text(
                                                  'Nenhum registro encontrado na nuvem para esta empresa.',
                                                  style: TextStyle(
                                                    color: Colors.white38,
                                                    fontSize: 12,
                                                  ),
                                                )
                                              else ...[
                                                const Text(
                                                  'Serão apagados na nuvem:',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                                const SizedBox(height: 6),
                                                ...tabelasComDados.map(
                                                  (e) => Text(
                                                    '  • ${e.key}: ${e.value} registro(s)',
                                                    style: const TextStyle(
                                                      color: Colors.white60,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(height: 6),
                                                Text(
                                                  'Total: $total registro(s)',
                                                  style: const TextStyle(
                                                    color: Colors.amberAccent,
                                                    fontSize: 12,
                                                  ),
                                                ),
                                              ],
                                              const SizedBox(height: 16),
                                              const Text(
                                                'Para confirmar, digite APAGAR:',
                                                style: TextStyle(
                                                  color: Colors.white70,
                                                  fontSize: 12,
                                                ),
                                              ),
                                              const SizedBox(height: 6),
                                              TextField(
                                                autofocus: true,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                ),
                                                decoration:
                                                    const InputDecoration(
                                                      hintText: 'APAGAR',
                                                      hintStyle: TextStyle(
                                                        color: Colors.white24,
                                                      ),
                                                      isDense: true,
                                                    ),
                                                onChanged: (valor) {
                                                  final ok = valor
                                                          .trim()
                                                          .toUpperCase() ==
                                                      'APAGAR';
                                                  if (ok != liberado) {
                                                    setDialogState(
                                                      () => liberado = ok,
                                                    );
                                                  }
                                                },
                                              ),
                                            ],
                                          ),
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(dialogContext, false),
                                            child: const Text(
                                              'Cancelar',
                                              style: TextStyle(
                                                color: Colors.white54,
                                              ),
                                            ),
                                          ),
                                          TextButton(
                                            onPressed: liberado
                                                ? () => Navigator.pop(
                                                    dialogContext,
                                                    true,
                                                  )
                                                : null,
                                            child: Text(
                                              'Sim, Apagar Tudo',
                                              style: TextStyle(
                                                color: liberado
                                                    ? Colors.red
                                                    : Colors.white24,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                );
                              },
                            );

                            if (confirmar == true) {
                              try {
                                final resultado = await dataService
                                    .deletarTudoNoSupabaseDestaEmpresa(
                                      empresaIdEsperada: empresaId,
                                    );
                                final qtd = resultado.removidos.values.fold<int>(
                                  0,
                                  (soma, v) => soma + v,
                                );
                                final protegidos = resultado.preservados
                                    .values
                                    .fold<int>(0, (soma, v) => soma + v);
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      protegidos > 0
                                          ? '🔥 Nuvem limpa: $qtd registro(s) de "$empresaNome" removidos. '
                                                '$protegidos registro(s) preservado(s) por pertencerem a OUTRA empresa.'
                                          : '🔥 Nuvem limpa: $qtd registro(s) removidos de "$empresaNome".',
                                    ),
                                  ),
                                );
                              } catch (e) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('❌ $e'),
                                    backgroundColor: Colors.red.shade900,
                                  ),
                                );
                              }
                            }
                          },
                        ),
                      ],
                    ),
                  );
                },
              ),
            // ===============================================

            // ---- Personalizar layout da Home (arrastar os botões) ----
            // Entra/sai do modo edição. Só faz sentido na página do menu (0).
            if (!ehCelular && _currentPage == 0 && !_editandoLayout)
              IconButton(
                icon: const Icon(
                  Icons.dashboard_customize_outlined,
                  color: Colors.tealAccent,
                ),
                tooltip:
                    'Personalizar layout — arraste os botões como preferir',
                onPressed: _alternarModoLayout,
              ),
            if (_editandoLayout) ...[
              if (_customOrder != null)
                IconButton(
                  icon: const Icon(Icons.restore, color: Colors.orangeAccent),
                  tooltip: 'Restaurar a ordem padrão dos botões',
                  onPressed: () {
                    _resetarOrdem();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Ordem dos botões restaurada para o padrão',
                        ),
                      ),
                    );
                  },
                ),
              TextButton.icon(
                onPressed: _alternarModoLayout,
                icon: const Icon(Icons.check_circle, color: Colors.greenAccent),
                label: const Text(
                  'Concluir',
                  style: TextStyle(
                    color: Colors.greenAccent,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],

            // Botão de Troca de Tema
            if (!ehCelular)
              Consumer<ThemeService>(
                builder: (context, themeService, _) {
                  return IconButton(
                    icon: Icon(
                      themeService.getThemeIcon(themeService.currentTheme),
                      color: Colors.blueAccent,
                    ),
                    tooltip: 'Trocar Tema Visual',
                    onPressed: () => _mostrarSeletorTema(context, themeService),
                  );
                },
              ),

            if (!ehCelular)
              IconButton(
                icon: Icon(
                  _currentPage == 0 ? Icons.dashboard : Icons.home,
                  color: _currentPage == 0
                      ? const Color(0xFFFF6B35)
                      : Colors.white70,
                ),
                tooltip: _currentPage == 0
                    ? 'Arraste para direita ou clique para Dashboard'
                    : 'Voltar para Home',
                onPressed: () {
                  if (_currentPage == 0) {
                    _pageController.nextPage(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                    );
                  } else {
                    _pageController.previousPage(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                    );
                  }
                },
              ),
            if (!ehCelular && _currentPage == 1)
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Atualizar Dashboard',
                onPressed: () {
                  // Forçar atualização do dashboard
                  setState(() {});
                },
              ),
            if (!ehCelular)
              PermissionWidget(
                permissao: TipoPermissao.financeiroVisualizar,
                child: IconButton(
                  icon: const Icon(Icons.calendar_today, color: Colors.blue),
                  tooltip: 'Agenda de Contas',
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => const AgendaContasPage(),
                      ),
                    );
                  },
                ),
              ),
            if (!ehCelular)
              PermissionWidget(
                permissao: TipoPermissao.financeiroVisualizar,
                child: IconButton(
                  icon: const Icon(Icons.payment, color: Colors.red),
                  tooltip: 'Contas a Pagar',
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => const ContasPagarPage(),
                      ),
                    );
                  },
                ),
              ),
            // Botão de Gerenciar Permissões - apenas para usuário master ou "user"
            if (!ehCelular)
              Builder(
                builder: (context) {
                  final authService = Provider.of<AuthService>(context);
                  final usuarioAtual = authService.usuarioAtual;

                  // Só mostra se for master ou "user"
                  final podeGerenciar =
                      usuarioAtual != null &&
                      (usuarioAtual.isMaster ||
                          usuarioAtual.email.toLowerCase() == 'user');

                  if (!podeGerenciar) {
                    return const SizedBox.shrink();
                  }

                  final isUser = usuarioAtual.email.toLowerCase() == 'user';

                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.security,
                          color: isUser ? Colors.blue : Colors.amber,
                        ),
                        tooltip: isUser
                            ? 'Gerenciar Permissoes (User - Todas as Empresas)'
                            : 'Gerenciar Permissoes (Master - Todas as Empresas)',
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) =>
                                  const GerenciarPermissoesPage(),
                            ),
                          );
                        },
                      ),
                    ],
                  );
                },
              ),
            if (kIsWeb)
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Hard Refresh (Limpar Cache)',
                onPressed: () => _fazerHardRefresh(context),
              ),
            // Identificação DESTE caixa (numeração das vendas: CX1-0001).
            // Fica no topo do app porque é config por computador, não por empresa.
            if (!ehCelular)
              Builder(
                builder: (context) {
                  final dataService = Provider.of<DataService>(context);
                  final nomeCaixa = dataService.nomeDoCaixa;
                  return IconButton(
                    icon: Badge(
                      isLabelVisible: nomeCaixa.isEmpty,
                      backgroundColor: Colors.amber,
                      label: const Icon(Icons.priority_high, size: 12),
                      child: const Icon(
                        Icons.point_of_sale,
                        color: Colors.greenAccent,
                      ),
                    ),
                    tooltip: nomeCaixa.isEmpty
                        ? 'Identificação deste caixa (sem nome: risco de número repetido entre PCs)'
                        : 'Identificação deste caixa (vendas numeradas como $nomeCaixa-0001)',
                    onPressed: () =>
                        mostrarDialogoIdentidadeDoCaixa(context, dataService),
                  );
                },
              ),
            // Botão Configuração da Empresa (Atalho Rápido)
            if (!ehCelular)
              Builder(
                builder: (context) {
                  final authService = Provider.of<AuthService>(context);
                  final dataService = Provider.of<DataService>(context);
                  final usuarioAtual = authService.usuarioAtual;

                  final podeAcessar =
                      usuarioAtual != null &&
                      (usuarioAtual.email.toLowerCase() == 'user' ||
                          usuarioAtual.isMaster);

                  if (!podeAcessar || dataService.empresaAtual == null) {
                    return const SizedBox.shrink();
                  }

                  return IconButton(
                    icon: const Icon(Icons.business, color: Colors.amber),
                    tooltip: 'Configurações de Impressão e Empresa',
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => AdicionarEmpresaPage(
                            empresa: dataService.empresaAtual,
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            if (!ehCelular)
              IconButton(
                icon: const Icon(Icons.logout),
                tooltip: 'Sair do sistema',
                onPressed: () => _fazerLogout(context),
              ),
          ],
        ),
        body: PageView(
          controller: _pageController,
          scrollDirection: Axis.horizontal,
          physics: const AlwaysScrollableScrollPhysics(),
          onPageChanged: (index) {
            setState(() {
              _currentPage = index;
            });
          },
          children: [
            // Página 0: Home (menu principal)
            SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.only(
                left: ehCelular ? 16 : 24,
                right: ehCelular ? 16 : 24,
                top: 0,
                bottom: 24,
              ),
              child: Transform.translate(
                offset: Offset(0, ehCelular ? 0 : -20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Logo principal
                    const ExodoLogo(
                      fontSize: 54, // Reduzido de 64
                      showSubtitle: true,
                    ),
                    const SizedBox(height: 16),

                    // Aviso de base local limpa: enquanto estiver assim, as listas
                    // ficam vazias de propósito e só "Puxar Nuvem" traz os dados.
                    Consumer<DataService>(
                      builder: (context, dataService, _) {
                        if (!dataService.baseLocalLimpa) {
                          return const SizedBox.shrink();
                        }
                        return Container(
                          margin: const EdgeInsets.only(bottom: 16),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.orangeAccent.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.orangeAccent.withOpacity(0.45),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.warning_amber_rounded,
                                color: Colors.orangeAccent,
                              ),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Text(
                                  'Base local vazia (Limpar Local feito). Nada é recarregado '
                                  'automaticamente — clique em "Puxar Nuvem" para baixar tudo de novo.',
                                  style: TextStyle(
                                    color: Colors.orangeAccent,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),

                    // Grid de botões de navegação
                    _buildNavigationGrid(context),
                  ],
                ),
              ),
            ),
            // Página 1: Dashboard
            const DashboardPage(showAppBar: false),
          ],
        ),
      ),
    );
  }

  @override
  bool _verificouAtualizacaoAuto = false;

  /// Aplica sozinha a versão publicada (inclusive por empresa e downgrade com
  /// `!`), sem exigir que o usuário clique em "BAIXAR E INSTALAR".
  Future<void> _verificarAtualizacaoAutomatica() async {
    if (kIsWeb || !Platform.isWindows) return;
    if (_verificouAtualizacaoAuto) return;
    _verificouAtualizacaoAuto = true;
    if (AppUpdateService.atualizacaoEmAndamento) return;
    // Instalação de desenvolvimento (Debug) roda o kernel_blob.bin, que o
    // pacote não troca: atualizar aqui nunca muda a versão e vira laço.
    if (AppUpdateService.instalacaoDeDesenvolvimento) {
      debugPrint(
        '>>> [HomePage] Instalação Debug: atualização automática desligada',
      );
      return;
    }

    try {
      final dataService = Provider.of<DataService>(context, listen: false);
      final authService = Provider.of<AuthService>(context, listen: false);
      final empresa = dataService.empresaAtual ?? authService.empresaAtual;
      if (empresa == null) return;

      final config = await AppUpdateService.verificarAtualizacao(
        empresaId: empresa.id,
        configsEmpresa: empresa.configuracoes,
      ).timeout(const Duration(seconds: 5));
      if (config == null || !mounted) return;

      final String url = (config['download_url'] ?? '').toString();
      final String versao = (config['version'] ?? '').toString();
      if (url.isEmpty || versao.isEmpty) return;
      if (AppUpdateService.atualizacaoEmAndamento) return;

      final progresso = ValueNotifier<double>(0);
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _AtualizacaoAutomaticaDialog(
          versao: versao,
          progresso: progresso,
        ),
      );

      final (ok, motivo) = await AppUpdateService.baixarEAplicarAtualizacao(
        url,
        (p) => progresso.value = p,
        publicadaEm: (config['publicada_em'] ?? '').toString(),
      );
      if (!ok) {
        // Fecha o progresso e avisa; se deu certo o app já fechou para a troca.
        if (mounted) {
          Navigator.of(context, rootNavigator: true).maybePop();
          _mostrarErroAtualizacao(motivo);
        }
        progresso.dispose();
      } else {
        progresso.dispose();
      }
    } catch (e) {
      debugPrint('>>> [HomePage] Erro na atualização automática: $e');
    }
  }

  void _mostrarErroAtualizacao(String motivo) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          'Atualização não aplicada: '
          '${motivo.isEmpty ? 'motivo desconhecido' : motivo}',
        ),
        backgroundColor: Colors.redAccent.shade200,
        duration: const Duration(seconds: 8),
      ),
    );
  }

  void initState() {
    super.initState();
    _inicializarMenu();
    _carregarOrdem();

    // Registra na nuvem a versão instalada DESTA empresa: é o que o painel da
    // central mostra na coluna "Instalada". Roda depois do login (é quando o
    // banco já tem a empresa) e falha em silêncio.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        final dataService = Provider.of<DataService>(context, listen: false);
        final authService = Provider.of<AuthService>(context, listen: false);
        // A versão é da instalação: reporta para TODAS as empresas que este
        // computador acessa, não só a que está aberta agora.
        AppUpdateService.reportarVersaoInstalada(
          dataService.empresaAtual?.id,
          outrasEmpresas: authService.empresas.map((e) => e.id),
        ).catchError((Object e) {
          debugPrint('>>> [HomePage] Falha ao reportar versão: $e');
        });

        // Atualização automática: aqui a empresa JÁ é conhecida (o boot checa
        // antes do login e, sem empresa, o direcionamento por empresa passava
        // batido — por isso a versão só aparecia para baixar na mão).
        _verificarAtualizacaoAutomatica();

        // No Windows (Terminal do Caixa), garante que o monitor de impressão
        // remota está ativo. A empresa precisa ser lida AQUI: o callback do
        // initState roda depois do login, quando ela já está disponível.
        final empresaCaixa = dataService.empresaAtual ?? authService.empresaAtual;
        if (FilaImpressaoService.ehTerminalCaixaWindows && empresaCaixa != null) {
          FilaImpressaoService.instance.iniciarMonitoramento(empresa: empresaCaixa);
        }
      } catch (e) {
        debugPrint('>>> [HomePage] Falha ao reportar versão: $e');
      }
    });

    // Escutar alterações de conectividade no DataService para exibir alerta offline
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        final dataService = Provider.of<DataService>(context, listen: false);
        _wasOffline = dataService.isOffline;
        dataService.addListener(_onDataServiceChanged);

        // Se já inicializar offline, exibir o alerta imediatamente
        if (dataService.isOffline) {
          _mostrarAlertaOffline();
        }
      } catch (e) {
        debugPrint(
          '>>> [HomePage] Erro ao registrar listener de conectividade: $e',
        );
      }
    });

    // Verificar se o Sincronizador e o Bridge estão rodando e tentar iniciá-los se for Desktop Windows
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!kIsWeb && Platform.isWindows) {
        // 1. Verificar Sincronizador Nuvem
        final syncRunning =
            await SincronizadorManagerService.isSincronizadorRunning();
        if (!syncRunning) {
          final syncStarted =
              await SincronizadorManagerService.startSincronizador();
          if (!syncStarted && mounted) {
            _mostrarAlertaSincronizadorFechado();
          }
        }

        // 2. Verificar Bridge (Nuvemzinha)
        final installed = await BridgeManagerService.isBridgeInstalled();
        if (installed) {
          final running = await BridgeManagerService.isBridgeRunning();
          if (!running) {
            // Tentar iniciar automaticamente
            final started = await BridgeManagerService.startBridge();
            if (!started && mounted) {
              _mostrarAlertaNuvemFechada();
            }
          }
        } else {
          // Se não estiver instalado mas o usuário precisa da nuvemzinha
          if (mounted) {
            _mostrarAlertaNuvemNaoInstalada();
          }
        }
      }
    });

    // Verificar automação fiscal (envio mensal para contabilidade)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      FiscalAutomationService.verificarEEnviar(context);
    });

    // Se temos uma página inicial via URL, navegar para ela após o build
    if (widget.initialPage != null &&
        widget.initialPage != 'home' &&
        widget.initialPage != '') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navegarParaPaginaInicial(widget.initialPage!);
      });
    }
  }

  @override
  void didUpdateWidget(HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Se a página inicial mudar via URL (ex: navegação back/forward no browser)
    if (widget.initialPage != oldWidget.initialPage &&
        widget.initialPage != null &&
        widget.initialPage != 'home' &&
        widget.initialPage != '') {
      debugPrint(
        '>>> [HomePage] Rota mudou via Widget Update: ${widget.initialPage}',
      );
      _navegarParaPaginaInicial(widget.initialPage!);
    }
  }

  void _navegarParaPaginaInicial(String route) {
    Widget? page;
    String? urlPath;

    switch (route) {
      case 'clientes':
        page = const ClientesPage();
        urlPath = '/clientes';
        break;
      case 'produtos':
        page = ProdutosPage();
        urlPath = '/produtos';
        break;
      case 'servico':
      case 'servicos':
        page = ServicosPage();
        urlPath = '/servicos';
        break;
      case 'pedidos':
        page = const PedidosPage();
        urlPath = '/pedidos';
        break;
      case 'venda-direta':
      case 'pdv':
        page = VendaDiretaPage();
        urlPath = '/pdv';
        break;
      case 'entrada-mercadorias':
        page = const EntradaMercadoriasPage();
        urlPath = '/entrada-mercadorias';
        break;
      case 'pedidos-compra':
      case 'pedidos_compra':
        page = const PedidosCompraPage();
        urlPath = '/pedidos-compra';
        break;
      case 'contas-pagar':
        page = const ContasPagarPage();
        urlPath = '/contas-pagar';
        break;
      case 'agenda-contas':
        page = const AgendaContasPage();
        urlPath = '/agenda-contas';
        break;
      case 'cozinha-bar':
        page = const CozinhaBarPage();
        urlPath = '/cozinha-bar';
        break;
      case 'monitor-producao':
        page = const MonitorProducaoPage();
        urlPath = '/monitor-producao';
        break;
      case 'departamentos':
        page = const CadastroDepartamentosPage();
        urlPath = '/departamentos';
        break;
      case 'estoques':
        page = const EstoquesPage();
        urlPath = '/estoques';
        break;
      case 'mesas':
        page = CozinhaMesasFuncionarioPage();
        urlPath = '/mesas';
        break;
      case 'links-vendedores':
        page = const GerenciarLinksVendedoresPage();
        urlPath = '/links-vendedores';
        break;
      case 'vendedor-dashboard':
        page = const VendedorDashboardPage();
        urlPath = '/vendedor-dashboard';
        break;
      case 'funcionarios':
        page = const FuncionariosPage();
        urlPath = '/funcionarios';
        break;
      case 'personalizar-loja':
        page = const PersonalizarLojaPage();
        urlPath = '/personalizar-loja';
        break;
      case 'agenda-pet':
        page = AgendaServicosPage();
        urlPath = '/agenda-pet';
        break;
      case 'gerenciar-imagens':
        page = const GerenciarImagensPage();
        urlPath = '/gerenciar-imagens';
        break;
      case 'caixa':
        page = const CaixaPage();
        urlPath = '/caixa';
        break;
      case 'comissoes':
        page = const ComissoesPage();
        urlPath = '/comissoes';
        break;
      case 'entregas':
        page = const EntregasPage();
        urlPath = '/entregas';
        break;
      case 'romaneios':
        page = const RomaneiosPage();
        urlPath = '/romaneios';
        break;
      case 'motoboys':
        page = const MotoristasPage();
        urlPath = '/motoboys';
        break;
      case 'empresas':
        page = const EmpresasPage();
        urlPath = '/empresas';
        break;
      case 'taxas-entrega':
        page = const TaxasEntregaPage();
        urlPath = '/taxas-entrega';
        break;
      case 'gerenciar-permissoes':
        page = const GerenciarPermissoesPage();
        urlPath = '/gerenciar-permissoes';
        break;
      case 'historico-vendas':
        page = const HistoricoVendasPage();
        urlPath = '/historico-vendas';
        break;
      case 'historico-operacoes':
        page = const HistoricoOperacoesPage();
        urlPath = '/historico-operacoes';
        break;
      case 'gerenciar-usuarios':
        final empresa = Provider.of<DataService>(
          context,
          listen: false,
        ).empresaAtual;
        if (empresa != null) {
          page = GerenciarUsuariosPage(empresa: empresa);
        }
        urlPath = '/gerenciar-usuarios';
        break;
      case 'trocas-devolucoes':
        page = const TrocasDevolucoesBuscarPage();
        urlPath = '/trocas-devolucoes';
        break;
      case 'configuracoes-agenda':
        page = const ConfiguracoesAgendaPage();
        urlPath = '/configuracoes-agenda';
        break;
      case 'whatsapp':
        page = const WhatsAppGerenciamentoPage();
        urlPath = '/whatsapp';
        break;
      case 'integracoes':
      case 'ifood':
        page = const IntegracoesPage();
        urlPath = '/integracoes';
        break;
      case 'central-nuvem':
      case 'central_nuvem':
        final usuario = Provider.of<AuthService>(
          context,
          listen: false,
        ).usuarioAtual;
        if (kIsWeb &&
            (usuario?.isMaster == true ||
                usuario?.email.toLowerCase() == 'user')) {
          page = const CentralNuvemPage();
          urlPath = '/central-nuvem';
        }
        break;
    }

    if (page != null) {
      debugPrint('>>> [HomePage] Navegação automática para: $route');

      // Se for Web, garantir que o link original seja mantido/atualizado
      if (kIsWeb && urlPath != null) {
        html_helper.updateUrl(urlPath, replace: true);
      }

      // Usar push mas verificar se já não estamos nela
      Navigator.push(context, MaterialPageRoute(builder: (_) => page!)).then((
        _,
      ) {
        // Ao voltar, garante que a URL volte para home (/)
        if (kIsWeb) {
          html_helper.updateUrl('/');
        }
      });
    }
  }

  void _mostrarSeletorTema(BuildContext context, ThemeService themeService) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Column(
          children: [
            Icon(Icons.palette_outlined, color: Colors.blueAccent, size: 40),
            SizedBox(height: 12),
            Text(
              'Escolha o Visual',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              'Selecione uma paleta para o sistema',
              style: TextStyle(
                color: Colors.white54,
                fontSize: 13,
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 320,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: AppThemeType.values.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final type = AppThemeType.values[index];
              final isSelected = themeService.currentTheme == type;

              final config = themeService.getThemeConfig(
                Colors.blue,
                Colors.blueGrey,
              );

              // Cores estáticas para o preview para evitar recursão ou complexidade desnecessária no loop
              Color prim, sec, bg;
              bool isLight = false;

              if (type == AppThemeType.purple) {
                prim = const Color(0xFF6200EE);
                sec = const Color(0xFF9575CD);
                bg = const Color(0xFF0F0E17);
              } else if (type == AppThemeType.ocean) {
                prim = const Color(0xFF00BFA5);
                sec = const Color(0xFF01579B);
                bg = const Color(0xFF010B13);
              } else if (type == AppThemeType.emerald) {
                prim = const Color(0xFF43A047);
                sec = const Color(0xFFC0CA33);
                bg = const Color(0xFF0A140B);
              } else if (type == AppThemeType.snow) {
                prim = const Color(0xFF2196F3);
                sec = const Color(0xFF64B5F6);
                bg = const Color(0xFFF8F9FA);
                isLight = true;
              } else if (type == AppThemeType.sand) {
                prim = const Color(0xFF795548);
                sec = const Color(0xFFA1887F);
                bg = const Color(0xFFF5F5F0);
                isLight = true;
              } else if (type == AppThemeType.diamond) {
                prim = const Color(0xFF1976D2);
                sec = const Color(0xFF0D47A1);
                bg = const Color(0xFF010A1A);
              } else {
                prim = Colors.blue;
                sec = Colors.blueGrey;
                bg = const Color(0xFF10151B);
              }

              return InkWell(
                onTap: () {
                  themeService.setTheme(type);
                  Navigator.pop(context);
                },
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? Colors.blueAccent.withOpacity(0.1)
                        : Colors.white.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isSelected ? Colors.blueAccent : Colors.white10,
                      width: 2,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: [bg, prim, sec]),
                          borderRadius: BorderRadius.circular(12),
                          border: isLight
                              ? Border.all(color: Colors.black12)
                              : null,
                        ),
                        child: Icon(
                          themeService.getThemeIcon(type),
                          color: isLight ? Colors.black54 : Colors.white70,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              themeService.getThemeName(type),
                              style: TextStyle(
                                color: isSelected
                                    ? Colors.blueAccent
                                    : Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              isLight
                                  ? 'Claro / Minimalista'
                                  : 'Escuro / Moderno',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (isSelected)
                        const Icon(
                          Icons.check_circle,
                          color: Colors.blueAccent,
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  String? _ultimoErroSync;

  void _onDataServiceChanged() {
    if (!mounted) return;
    try {
      final dataService = Provider.of<DataService>(context, listen: false);
      final isOffline = dataService.isOffline;
      final erroSync = dataService.ultimoErroSync;

      if (_wasOffline == null) {
        _wasOffline = isOffline;
        if (isOffline) {
          _mostrarAlertaOffline();
        }
      } else if (_wasOffline != isOffline) {
        _wasOffline = isOffline;
        if (isOffline) {
          _mostrarAlertaOffline();
        } else {
          // Conexão voltou - mostrar alerta
          _mostrarAlertaOnline();
        }
      }

      // Alerta se o ícone da nuvenzinha der erro (transição de null/diferente
      // para um novo erro). Quando a nuvem está PAUSADA (offline/cota), o
      // estado offline já explica tudo — não abre o popup VERMELHO técnico por
      // cima do aviso calmo (evita assustar o usuário com stack/payload).
      if (isOffline) {
        _ultimoErroSync = erroSync;
      } else if (erroSync != null && erroSync != _ultimoErroSync) {
        _ultimoErroSync = erroSync;
        _mostrarAlertaErroSync(erroSync);
      } else if (erroSync == null) {
        _ultimoErroSync = null;
      }
    } catch (_) {}
  }

  /// Abre as novidades da versão (clique no chip `V1.0.xx` do topo).
  void _mostrarNovidadesDaVersao() {
    final dataService = Provider.of<DataService>(context, listen: false);
    final authService = Provider.of<AuthService>(context, listen: false);
    final empresa = dataService.empresaAtual ?? authService.empresaAtual;
    NovidadesVersaoDialog.mostrar(
      context,
      empresaId: empresa?.id,
      configuracoesDaEmpresa: empresa?.configuracoes,
    );
  }

  /// True enquanto um alerta (offline / erro de sync) está na tela.
  bool _alertaAberto = false;

  /// Abre um alerta de forma segura.
  ///
  /// O `NotificationListener` pode disparar várias vezes em sequência (ex.:
  /// durante o salvamento automático) e antes disso o `showDialog` era chamado
  /// direto de dentro do listener: se o usuário fechasse o diálogo de ajuste de
  /// estoque no mesmo instante, dois `Navigator.pop` disputavam a mesma rota e
  /// o Flutter derrubava a tela com
  /// `'_dependents.isEmpty': is not true`. Agora o alerta só abre no próximo
  /// frame e nunca empilha sobre outro alerta já aberto.
  void _mostrarAlertaSeguro(
    WidgetBuilder builder, {
    bool barrierDismissible = true,
  }) {
    if (!mounted || _alertaAberto) return;
    _alertaAberto = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _alertaAberto = false;
        return;
      }
      try {
        await showDialog(
          context: context,
          barrierDismissible: barrierDismissible,
          builder: builder,
        );
      } finally {
        _alertaAberto = false;
      }
    });
  }

  void _mostrarAlertaErroSync(String erro) {
    if (!mounted) return;
    _mostrarAlertaSeguro(
      (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.redAccent, width: 1),
        ),
        title: const Row(
          children: [
            Icon(Icons.cloud_off, color: Colors.redAccent, size: 28),
            SizedBox(width: 12),
            Text(
              'Erro na Sincronização',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
          ],
        ),
        content: Scrollbar(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Ocorreu uma falha ao tentar sincronizar os dados com a nuvem:',
                  style: TextStyle(
                    color: Colors.white70,
                    height: 1.4,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.maxFinite,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.redAccent.withOpacity(0.3),
                    ),
                  ),
                  child: Text(
                    erro,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'O sistema continuará tentando sincronizar em segundo plano de forma automática.',
                  style: TextStyle(color: Colors.white60, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.redAccent.withOpacity(0.2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                'Fechar',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _mostrarAlertaOffline() {
    if (!mounted) return;
    _mostrarAlertaSeguro(
      barrierDismissible: false, // Força o clique no Ok
      (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.orangeAccent, width: 1),
        ),
        title: const Row(
          children: [
            Icon(Icons.cloud_done, color: Colors.orangeAccent, size: 28),
            SizedBox(width: 12),
            Text(
              'Nuvem pausada',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
          ],
        ),
        content: const Text(
          'A sincronização com a nuvem está pausada no momento, mas está tudo certo.\n\n'
          'Pode continuar trabalhando normalmente: tudo o que você fizer é salvo neste '
          'computador na hora. Assim que a nuvem voltar, o sistema sincroniza tudo sozinho, '
          'sem você precisar fazer nada.',
          style: TextStyle(color: Colors.white70, height: 1.4, fontSize: 15),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.orangeAccent.withOpacity(0.2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                'Ok, entendi',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _mostrarAlertaNuvemFechada() {
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.orangeAccent, width: 1),
        ),
        title: const Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: Colors.orangeAccent,
              size: 28,
            ),
            SizedBox(width: 12),
            Text(
              'Emissor NFC-e Fechado',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
          ],
        ),
        content: const Text(
          'O sincronizador local da nuvemzinha (NFC-e Bridge) não está respondendo.\n\n'
          'Por favor, abra o aplicativo "ExodoNfceBridge.exe" na pasta C:\\ExodoNFCe\\ ou '
          'no seu Desktop para garantir a emissão correta de notas e sincronização.',
          style: TextStyle(color: Colors.white70, height: 1.4, fontSize: 15),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              final started = await BridgeManagerService.startBridge();
              if (started && mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('✅ Emissor local iniciado com sucesso!'),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            },
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.blueAccent.withOpacity(0.2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                'Tentar Iniciar',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white70,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text('Fechar'),
            ),
          ),
        ],
      ),
    );
  }

  void _mostrarAlertaNuvemNaoInstalada() {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.amber, width: 1),
        ),
        title: const Row(
          children: [
            Icon(Icons.info_outline, color: Colors.amber, size: 28),
            SizedBox(width: 12),
            Text(
              'Sincronizador Não Instalado',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
          ],
        ),
        content: Text(
          'O Emissor local NFC-e (Bridge) não foi localizado no caminho padrão.\n\n'
          '${BridgeManagerService.getInstallationInstructions()}',
          style: const TextStyle(
            color: Colors.white70,
            height: 1.4,
            fontSize: 13,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.amber.withOpacity(0.2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                'Entendido',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _mostrarAlertaSincronizadorFechado() {
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.redAccent, width: 1),
        ),
        title: const Row(
          children: [
            Icon(Icons.sync_problem, color: Colors.redAccent, size: 28),
            SizedBox(width: 12),
            Text(
              'Sincronizador Fechado',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
          ],
        ),
        content: const Text(
          'O "SincronizadorNuvem.exe" não está rodando.\n\n'
          'Este serviço é indispensável para enviar e receber dados com a nuvem (Supabase).\n'
          'Deseja tentar abrir o sincronizador agora?',
          style: TextStyle(color: Colors.white70, height: 1.4, fontSize: 15),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              final started =
                  await SincronizadorManagerService.startSincronizador();
              if (started && mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      '✅ Sincronizador de Nuvem iniciado com sucesso!',
                    ),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            },
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.blueAccent.withOpacity(0.2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                'Abrir Agora',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white70,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text('Fechar'),
            ),
          ),
        ],
      ),
    );
  }

  void _mostrarAlertaOnline() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Row(
          children: [
            Icon(Icons.cloud_done, color: Colors.white),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Nuvem voltou! Sincronizando automaticamente o que ficou pendente...',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 4),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  @override
  void dispose() {
    try {
      final dataService = Provider.of<DataService>(context, listen: false);
      dataService.removeListener(_onDataServiceChanged);
    } catch (_) {}
    _pageController.dispose();
    super.dispose();
  }

  /// Abre uma página por push (usado pelos atalhos da barra inferior).
  Future<void> _abrirPagina(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }

  /// Barra de navegação inferior — aparece só no celular.
  ///
  /// Dá acesso rápido às áreas mais usadas (Início, Painel, PDV, Clientes) e ao
  /// "Mais", que abre o menu completo em folha, com todos os botões da Home.
  Widget _buildBottomNav(BuildContext context) {
    const double altura = 70;
    // SafeArea embaixo: a barra de gestos do Android não pode cobrir os
    // atalhos (no modo edge-to-edge ela flutua sobre o app).
    return SafeArea(
      top: false,
      child: Container(
      decoration: BoxDecoration(
        color: const Color(0xFF12161C),
        border: Border(top: BorderSide(color: Colors.white.withOpacity(0.08))),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.45),
            blurRadius: 14,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: NavigationBarTheme(
        data: NavigationBarThemeData(
          backgroundColor: Colors.transparent,
          indicatorColor: const Color(0xFFFF6B35).withOpacity(0.18),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final sel = states.contains(WidgetState.selected);
            return TextStyle(
              fontSize: 11,
              fontWeight: sel ? FontWeight.bold : FontWeight.w500,
              color: sel ? const Color(0xFFFF6B35) : Colors.white60,
            );
          }),
          iconTheme: WidgetStateProperty.resolveWith((states) {
            final sel = states.contains(WidgetState.selected);
            return IconThemeData(
              color: sel ? const Color(0xFFFF6B35) : Colors.white60,
              size: 26,
            );
          }),
        ),
        child: NavigationBar(
          height: altura,
          backgroundColor: Colors.transparent,
          elevation: 0,
          selectedIndex: _currentPage.clamp(0, 1),
          onDestinationSelected: (index) {
            toqueHaptico();
            switch (index) {
              case 0:
                _pageController.animateToPage(
                  0,
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOut,
                );
                break;
              case 1:
                _pageController.animateToPage(
                  1,
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOut,
                );
                break;
              case 2:
                _abrirPagina(VendaDiretaPage());
                break;
              case 3:
                _abrirPagina(const ClientesPage());
                break;
              case 4:
                _abrirMenuMais();
                break;
            }
          },
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.grid_view_rounded),
              selectedIcon: Icon(Icons.grid_view_rounded),
              label: 'Início',
            ),
            NavigationDestination(
              icon: Icon(Icons.insights_outlined),
              selectedIcon: Icon(Icons.insights),
              label: 'Painel',
            ),
            NavigationDestination(
              icon: Icon(Icons.point_of_sale_outlined),
              selectedIcon: Icon(Icons.point_of_sale),
              label: 'PDV',
            ),
            NavigationDestination(
              icon: Icon(Icons.people_outline),
              selectedIcon: Icon(Icons.people),
              label: 'Clientes',
            ),
            NavigationDestination(
              icon: Icon(Icons.apps),
              selectedIcon: Icon(Icons.apps),
              label: 'Mais',
            ),
          ],
        ),
      ),
    ),
    );
  }

  /// Folha inferior com TODOS os itens do menu (para o botão "Mais").
  Future<void> _abrirMenuMais() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF12161C),
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          minChildSize: 0.4,
          maxChildSize: 0.95,
          builder: (ctx, scrollController) {
            final itens = _orderedMenuItems;
            return Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 4, 20, 12),
                  child: Row(
                    children: [
                      Icon(Icons.apps, color: Color(0xFFFF6B35), size: 22),
                      SizedBox(width: 10),
                      Text(
                        'Menu completo',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    itemCount: itens.length,
                    itemBuilder: (ctx, i) =>
                        _buildSheetTile(sheetContext, itens[i]),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// Item da folha "Mais": respeita as mesmas travas de tela e permissão do
  /// grid da Home, para não mostrar atalho que o usuário não pode abrir.
  Widget _buildSheetTile(BuildContext sheetContext, Map<String, dynamic> item) {
    final authService = Provider.of<AuthService>(context, listen: false);
    final usuario = authService.usuarioAtual;

    if (item['tela'] != null) {
      if (!TelaAccessHelper.podeAcessarTela(
        usuario,
        authService.empresaAtual,
        item['tela'] as TelaSistema,
      )) {
        return const SizedBox.shrink();
      }
    }
    if (item['permissao'] != null) {
      if (!PermissionHelper.temPermissao(
        usuario,
        item['permissao'] as TipoPermissao,
      )) {
        return const SizedBox.shrink();
      }
    }

    final Color cor = item['color'] as Color;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: Colors.white.withOpacity(0.04),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            final page = item['page'](context) as Widget;
            Navigator.of(sheetContext).pop();
            Navigator.push(context, MaterialPageRoute(builder: (_) => page));
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: cor.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: cor.withOpacity(0.35)),
                  ),
                  child: Icon(item['icon'] as IconData, color: cor, size: 22),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item['title'] as String,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (item['subtitle'] != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          item['subtitle'] as String,
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.5),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: Colors.white.withOpacity(0.4)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Menu "⋮" do topo no celular: guarda as ações que não cabem na AppBar.
  Widget _buildMobileOverflowMenu(BuildContext context) {
    final dataService = Provider.of<DataService>(context, listen: false);
    final authService = Provider.of<AuthService>(context, listen: false);
    final usuario = authService.usuarioAtual;
    final isMaster =
        usuario?.isMaster == true || usuario?.email.toLowerCase() == 'user';
    final podeGerirEmpresa =
        usuario != null &&
        (usuario.isAdmin ||
            usuario.isMaster ||
            usuario.isGerente ||
            usuario.email.toLowerCase() == 'user');
    final podeFinanceiro = PermissionHelper.temPermissao(
      usuario,
      TipoPermissao.financeiroVisualizar,
    );

    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert),
      tooltip: 'Mais opções',
      color: const Color(0xFF1E1E2E),
      position: PopupMenuPosition.under,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (value) {
        switch (value) {
          case 'inicio':
            _pageController.animateToPage(
              0,
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOut,
            );
            break;
          case 'dashboard':
            _pageController.animateToPage(
              1,
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOut,
            );
            break;
          case 'caixa':
            mostrarDialogoIdentidadeDoCaixa(context, dataService);
            break;
          case 'empresa':
            final empresa = dataService.empresaAtual;
            if (empresa != null) {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => AdicionarEmpresaPage(empresa: empresa),
                ),
              );
            }
            break;
          case 'permissoes':
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const GerenciarPermissoesPage(),
              ),
            );
            break;
          case 'tema':
            _mostrarSeletorTema(
              context,
              Provider.of<ThemeService>(context, listen: false),
            );
            break;
          case 'personalizar':
            _alternarModoLayout();
            break;
          case 'agenda':
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AgendaContasPage()),
            );
            break;
          case 'contas_pagar':
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ContasPagarPage()),
            );
            break;
          case 'sair':
            _fazerLogout(context);
            break;
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        _menuItem(
          'inicio',
          Icons.home_rounded,
          'Início',
          selecionado: _currentPage == 0,
        ),
        _menuItem(
          'dashboard',
          Icons.insights,
          'Painel / Dashboard',
          selecionado: _currentPage == 1,
        ),
        const PopupMenuDivider(),
        _menuItem('caixa', Icons.point_of_sale, 'Identificação do caixa'),
        if (podeFinanceiro)
          _menuItem('agenda', Icons.calendar_today, 'Agenda de contas'),
        if (podeFinanceiro)
          _menuItem('contas_pagar', Icons.payment, 'Contas a pagar'),
        if (podeGerirEmpresa)
          _menuItem('empresa', Icons.business, 'Configurações da empresa'),
        if (isMaster)
          _menuItem('permissoes', Icons.security, 'Gerenciar permissões'),
        _menuItem(
          'personalizar',
          Icons.dashboard_customize_outlined,
          'Personalizar layout',
        ),
        _menuItem('tema', Icons.palette_outlined, 'Trocar tema'),
        const PopupMenuDivider(),
        _menuItem(
          'sair',
          Icons.logout,
          'Sair do sistema',
          cor: Colors.redAccent,
        ),
      ],
    );
  }

  PopupMenuItem<String> _menuItem(
    String value,
    IconData icon,
    String label, {
    bool selecionado = false,
    Color? cor,
  }) {
    final Color corIcone =
        cor ?? (selecionado ? const Color(0xFFFF6B35) : Colors.white70);
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 20, color: corIcone),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: cor ?? Colors.white,
                fontSize: 14,
                fontWeight: selecionado ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
          if (selecionado)
            const Icon(Icons.check, size: 16, color: Color(0xFFFF6B35)),
        ],
      ),
    );
  }

  Widget _buildCapsuleActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    bool isHovered = false;
    return Tooltip(
      message: tooltip,
      child: StatefulBuilder(
        builder: (context, setState) {
          return MouseRegion(
            onEnter: (_) => setState(() => isHovered = true),
            onExit: (_) => setState(() => isHovered = false),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              decoration: BoxDecoration(
                color: isHovered
                    ? color.withOpacity(0.18)
                    : color.withOpacity(0.08),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: isHovered
                      ? color.withOpacity(0.5)
                      : color.withOpacity(0.2),
                  width: 1.2,
                ),
                boxShadow: isHovered
                    ? [
                        BoxShadow(
                          color: color.withOpacity(0.15),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : [],
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, color: color, size: 14),
                        const SizedBox(width: 5),
                        Text(
                          label,
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.9),
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildNavigationGrid(BuildContext context) {
    final items = _orderedMenuItems;

    return Column(
      children: [
        // Faixa de instrução do modo "Personalizar layout".
        if (_editandoLayout)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.tealAccent.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.tealAccent.withOpacity(0.35)),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.touch_app_outlined,
                    color: Colors.tealAccent,
                    size: 20,
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      "Modo personalizar: arraste os botões para a posição que achar melhor e clique em 'Concluir' no topo para salvar.",
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Grade de 2 colunas. Cada botão é, ao mesmo tempo, um alvo de soltura
        // (DragTarget) e uma fonte de arraste (Draggable/LongPressDraggable).
        LayoutBuilder(
          builder: (context, constraints) {
            final double width = constraints.maxWidth;
            // No celular os botões ficam mais próximos: cabem os dois lado a
            // lado com o título inteiro e sobram menos vãos.
            final double spacing = _ehCelular(context) ? 12.0 : 16.0;
            final double itemWidth = (width - spacing) / 2;

            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: List.generate(
                items.length,
                (index) => SizedBox(
                  width: itemWidth,
                  child: _buildDraggableItem(
                    context,
                    items[index],
                    index,
                    itemWidth,
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  /// Constrói um botão da Home que pode ser arrastado e recebido em outra
  /// posição. No modo "Personalizar layout" o arraste começa imediatamente
  /// (mouse/toque); fora dele, continua funcionando com pressão longa.
  Widget _buildDraggableItem(
    BuildContext context,
    Map<String, dynamic> item,
    int index,
    double itemWidth,
  ) {
    return DragTarget<int>(
      onWillAcceptWithDetails: (details) => details.data != index,
      onAcceptWithDetails: (details) => _reordenar(details.data, index),
      builder: (context, candidateData, rejectedData) {
        final destacado = candidateData.isNotEmpty;

        final Widget visual = AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          decoration: destacado
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.tealAccent, width: 2),
                )
              : null,
          child: _buildItemWidget(context, item, isEditMode: _editandoLayout),
        );

        final Widget feedback = SizedBox(
          width: itemWidth,
          child: Opacity(
            opacity: 0.85,
            child: _buildItemWidget(
              context,
              item,
              dragFeedback: true,
              isEditMode: _editandoLayout,
            ),
          ),
        );

        if (_editandoLayout) {
          // Modo edição: arraste imediato + cursor de "agarrar".
          return Draggable<int>(
            data: index,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: feedback,
            childWhenDragging: Opacity(opacity: 0.25, child: visual),
            child: MouseRegion(cursor: SystemMouseCursors.grab, child: visual),
          );
        }

        // Fora do modo edição o botão NÃO é arrastável. O reconhecedor de
        // pressão longa ficava com o gesto e o carrossel (PageView) não
        // deslizava para o lado no celular. Para reordenar, continua o modo
        // "Personalizar layout" (o Draggable acima vale só nele).
        return visual;
      },
    );
  }

  Widget _buildItemWidget(
    BuildContext context,
    Map<String, dynamic> item, {
    bool isFullWidth = false,
    bool dragFeedback = false,
    bool isEditMode = false,
  }) {
    Widget content = _buildNavButton(
      context,
      title: item['title'],
      subtitle: item['subtitle'],
      icon: item['icon'],
      color: item['color'],
      page: item['page'](context),
      isFullWidth: isFullWidth,
      isDragging: dragFeedback,
      isEditMode: isEditMode,
    );

    if (item['tela'] != null) {
      content = TelaAccessWidget(tela: item['tela'], child: content);
    }

    if (item['permissao'] != null) {
      content = PermissionWidget(permissao: item['permissao'], child: content);
    }

    return content;
  }

  Widget _buildNavButton(
    BuildContext context, {
    required String title,
    String? subtitle,
    required IconData icon,
    required Color color,
    required Widget page,
    bool isFullWidth = false,
    bool isDragging = false,
    bool isEditMode = false,
  }) {
    // No celular os botões ficam maiores (alvo de toque confortável); no
    // desktop mantêm os tamanhos compactos de sempre.
    final bool celular = _ehCelular(context);
    final iconSize = celular ? 30.0 : (isFullWidth ? 48.0 : 28.0);
    final iconPadding = celular ? 13.0 : (isFullWidth ? 20.0 : 12.0);
    final titleFontSize = celular ? 15.5 : (isFullWidth ? 24.0 : 15.0);
    final subtitleFontSize = celular ? 12.0 : (isFullWidth ? 14.0 : 11.0);
    final containerPadding = celular ? 16.0 : (isFullWidth ? 24.0 : 14.0);
    final spacing = celular ? 14.0 : (isFullWidth ? 16.0 : 12.0);

    bool isHovered = false;
    bool isPressed = false;

    return StatefulBuilder(
      builder: (context, setState) {
        return MouseRegion(
          onEnter: (_) => setState(() => isHovered = true),
          onExit: (_) => setState(() => isHovered = false),
          cursor: SystemMouseCursors.click,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            // No celular garante área de toque alta o suficiente.
            constraints: BoxConstraints(minHeight: celular ? 124 : 0),
            transform: Matrix4.identity()
              ..translate(
                isHovered ? 4.0 : 0.0,
                isHovered ? -2.0 : 0.0,
              ) // Leve movimento
              ..scale(
                isDragging
                    ? 1.05
                    : (isPressed ? 0.96 : (isHovered ? 1.02 : 1.0)),
              ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                // Feedback de "pressionado": encolhe levemente o botão enquanto
                // o dedo está na tela (reforça que o toque registrou).
                onHighlightChanged: (v) {
                  if (v != isPressed) setState(() => isPressed = v);
                },
                splashColor: color.withOpacity(0.15),
                highlightColor: color.withOpacity(0.08),
                // No modo "Personalizar layout" o toque NÃO navega: o botão
                // serve só para ser arrastado até a posição desejada.
                onTap: isEditMode
                    ? null
                    : () async {
                        // Retorno curto no dedo: o toque "entrou".
                        if (celular) await toqueHaptico();

                        // Sincronizar URL se estiver no Web
                        String? urlPath;
                        if (page is ClientesPage)
                          urlPath = '/clientes';
                        else if (page is ProdutosPage)
                          urlPath = '/produtos';
                        else if (page is ServicosPage)
                          urlPath = '/servicos';
                        else if (page is PedidosPage)
                          urlPath = '/pedidos';
                        else if (page is VendaDiretaPage)
                          urlPath = '/pdv';
                        else if (page is EntradaMercadoriasPage)
                          urlPath = '/entrada-mercadorias';
                        else if (page is PedidosCompraPage)
                          urlPath = '/pedidos-compra';
                        else if (page is ContasPagarPage)
                          urlPath = '/contas-pagar';
                        else if (page is AgendaContasPage)
                          urlPath = '/agenda-contas';
                        else if (page is CozinhaBarPage)
                          urlPath = '/cozinha-bar';
                        else if (page is MonitorProducaoPage)
                          urlPath = '/monitor-producao';
                        else if (page is CozinhaMesasFuncionarioPage)
                          urlPath = '/mesas';
                        else if (page is GerenciarLinksVendedoresPage)
                          urlPath = '/links-vendedores';
                        else if (page is VendedorDashboardPage)
                          urlPath = '/vendedor-dashboard';
                        else if (page is FuncionariosPage)
                          urlPath = '/funcionarios';
                        else if (page is PersonalizarLojaPage)
                          urlPath = '/personalizar-loja';
                        else if (page is AgendaServicosPage)
                          urlPath = '/agenda-pet';
                        else if (page is GerenciarImagensPage)
                          urlPath = '/gerenciar-imagens';
                        else if (page is TrocasDevolucoesBuscarPage)
                          urlPath = '/trocas-devolucoes';
                        else if (page is HistoricoVendasPage)
                          urlPath = '/historico-vendas';

                        if (kIsWeb && urlPath != null) {
                          html_helper.updateUrl(urlPath);
                        }

                        await Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => page),
                        );

                        // Ao retornar, volta a URL para a home (/)
                        if (kIsWeb) {
                          html_helper.updateUrl('/');
                        }
                      },
                borderRadius: BorderRadius.circular(16),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  padding: EdgeInsets.all(containerPadding),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        (isHovered
                            ? color.withOpacity(0.15)
                            : const Color(0xFF1E1E2E).withOpacity(0.9)),
                        (isHovered
                            ? const Color(0xFF1E1E2E).withOpacity(0.95)
                            : const Color(0xFF161625).withOpacity(0.95)),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isEditMode
                          ? Colors.tealAccent.withOpacity(0.6)
                          : (isHovered ? color : color.withOpacity(0.2)),
                      width: isEditMode ? 2.0 : (isHovered ? 2.0 : 1.0),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: isHovered
                            ? color.withOpacity(0.2)
                            : color.withOpacity(0.05),
                        blurRadius: isHovered ? 15 : 10,
                        spreadRadius: isHovered ? 2 : 1,
                      ),
                    ],
                  ),
                  // Celular: ícone grande em cima e nome embaixo. O bloco
                  // fica quadrado e o alvo de toque é a área toda — bem mais
                  // fácil de acertar com o polegar do que a linha apertada do
                  // desktop.
                  child: celular
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 250),
                              padding: EdgeInsets.all(iconPadding),
                              decoration: BoxDecoration(
                                color: color.withOpacity(
                                  isPressed || isHovered ? 0.22 : 0.1,
                                ),
                                borderRadius: BorderRadius.circular(14),
                                boxShadow: isHovered
                                    ? [
                                        BoxShadow(
                                          color: color.withOpacity(0.3),
                                          blurRadius: 8,
                                        ),
                                      ]
                                    : [],
                              ),
                              child: Icon(icon, size: iconSize, color: color),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              title,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: titleFontSize,
                                height: 1.15,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            if (subtitle != null) ...[
                              const SizedBox(height: 3),
                              Text(
                                subtitle,
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: subtitleFontSize,
                                  color: Colors.white.withOpacity(0.5),
                                ),
                              ),
                            ],
                            if (isEditMode) ...[
                              const SizedBox(height: 4),
                              const Icon(
                                Icons.drag_indicator,
                                size: 20,
                                color: Colors.tealAccent,
                              ),
                            ],
                          ],
                        )
                      : Row(
                          children: [
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 250),
                              padding: EdgeInsets.all(iconPadding),
                              decoration: BoxDecoration(
                                color: isHovered
                                    ? color.withOpacity(0.2)
                                    : color.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(12),
                                boxShadow: isHovered
                                    ? [
                                        BoxShadow(
                                          color: color.withOpacity(0.3),
                                          blurRadius: 8,
                                          spreadRadius: 0,
                                        ),
                                      ]
                                    : [],
                              ),
                              child: Icon(icon, size: iconSize, color: color),
                            ),
                            SizedBox(width: spacing),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    style: TextStyle(
                                      fontSize: titleFontSize,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  if (subtitle != null) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      style: TextStyle(
                                        fontSize: subtitleFontSize,
                                        color: isHovered
                                            ? Colors.white.withOpacity(0.8)
                                            : Colors.white.withOpacity(0.5),
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            AnimatedOpacity(
                              duration: const Duration(milliseconds: 250),
                              opacity: isEditMode
                                  ? 1.0
                                  : (isHovered ? 1.0 : 0.2),
                              child: Icon(
                                isEditMode
                                    ? Icons.drag_indicator
                                    : Icons.chevron_right,
                                size: isEditMode ? 24 : 18,
                                color: isEditMode
                                    ? Colors.tealAccent
                                    : (isHovered ? color : Colors.white),
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Aviso da atualização automática: só progresso, sem botão — o app aplica,
/// fecha e reabre sozinho. Não dá para fechar no meio do download.
class _AtualizacaoAutomaticaDialog extends StatelessWidget {
  const _AtualizacaoAutomaticaDialog({
    required this.versao,
    required this.progresso,
  });

  final String versao;
  final ValueNotifier<double> progresso;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF1E1E2E),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Colors.blueAccent, width: 0.6),
      ),
      title: const Row(
        children: [
          Icon(Icons.system_update_alt, color: Colors.blueAccent, size: 22),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Atualizando o sistema',
              style: TextStyle(
                color: Color(0xFFE7E7F0),
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Baixando a versão $versao. O programa fecha e reabre sozinho — '
              'não desligue o computador agora.',
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            ValueListenableBuilder<double>(
              valueListenable: progresso,
              builder: (_, valor, __) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(
                    value: valor <= 0 ? null : valor,
                    minHeight: 8,
                    backgroundColor: Colors.white10,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    valor <= 0
                        ? 'Conectando...'
                        : '${(valor * 100).toStringAsFixed(0)}%',
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
