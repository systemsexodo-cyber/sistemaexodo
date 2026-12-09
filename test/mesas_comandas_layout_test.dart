import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sistema_exodo_novo/models/empresa.dart';
import 'package:sistema_exodo_novo/models/mesa_comanda.dart';
import 'package:sistema_exodo_novo/pages/controle_mesas_comandas_page.dart';
import 'package:sistema_exodo_novo/pages/cozinha_mesas_funcionario_page.dart';
import 'package:sistema_exodo_novo/services/auth_service.dart';
import 'package:sistema_exodo_novo/services/data_service.dart';
import 'package:sistema_exodo_novo/services/env_config.dart';
import 'package:sistema_exodo_novo/services/neon_config.dart';
import 'package:sistema_exodo_novo/services/sync_monitor_service.dart';
import 'package:sistema_exodo_novo/services/theme_service.dart';

Empresa _empresa() => Empresa(
      id: 'EMPRESA-MESAS-TESTE',
      razaoSocial: 'Empresa Teste Mesas',
      slug: 'empresa-teste-mesas',
      createdAt: DateTime(2026, 11, 3),
      updatedAt: DateTime(2026, 11, 3),
    );

MesaComanda _mesa(String id, String numero, {String? cliente}) => MesaComanda(
      id: id,
      tipo: TipoControle.mesa,
      numero: numero,
      clienteNome: cliente,
      status: 'Aberta',
      dataAbertura: DateTime.now().subtract(const Duration(minutes: 75)),
      itens: [
        ItemMesaComanda(
          id: 'item-$id-1',
          itemId: 'prod-1',
          nome: 'Prato Executivo',
          quantidade: 2,
          preco: 35.0,
          status: StatusItem.pendente,
        ),
        ItemMesaComanda(
          id: 'item-$id-2',
          itemId: 'prod-2',
          nome: 'Suco Natural',
          quantidade: 1,
          preco: 12.0,
          status: StatusItem.pronto,
        ),
      ],
    );

MesaComanda _comanda(String id, String numero, {String? cliente}) =>
    MesaComanda(
      id: id,
      tipo: TipoControle.comanda,
      numero: numero,
      clienteNome: cliente,
      status: 'Aberta',
      dataAbertura: DateTime.now().subtract(const Duration(minutes: 15)),
      itens: [
        ItemMesaComanda(
          id: 'item-$id-1',
          itemId: 'prod-3',
          nome: 'Refrigerante',
          quantidade: 1,
          preco: 8.5,
          status: StatusItem.pronto,
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final canal in const [
      'dev.fluttercommunity.plus/connectivity',
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
      'plugins.flutter.io/path_provider',
      'plugins.flutter.io/shared_preferences',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(canal),
        (call) async => null,
      );
    }
    for (final canal in const [
      'dev.fluttercommunity.plus/connectivity_status',
      'xyz.luan/audioplayers.global/events',
    ]) {
      messenger.setMockStreamHandler(
        EventChannel(canal),
        MockStreamHandler.inline(onListen: (args, sink) {}),
      );
    }

    EnvConfig.aplicarOverrides({
      'DB_HOST': 'banco-de-teste.invalid',
      'DB_HOST_FALLBACK': '',
      'DB_CLOUD_HOST': '',
    });
    NeonConfig.aplicarOverrides({
      'NEON_DATA_API_URL': '',
      'NEON_DATA_API_BASE_URL': '',
      'NEON_DATABASE_URL': '',
      'DATABASE_URL': '',
      'NEON_DATABASE_URL_UNPOOLED': '',
      'DATABASE_URL_UNPOOLED': '',
      'NEON_AUTH_BASE_URL': '',
      'NEON_AUTH_JWKS_URL': '',
      'NEON_FUNCTION_HELLO_BASE_URL': '',
      'NEON_FUNCTIONS_URL': '',
      'NEON_AWS_ENDPOINT_URL_S3': '',
      'AWS_ENDPOINT_URL_S3': '',
    });
  });

  Future<DataService> _criarDataService(WidgetTester tester) async {
    final ds = DataService();
    ds.setEmpresaAtual(_empresa());
    await tester.runAsync(() async {
      await ds.addMesaComanda(_mesa('m1', 'MESA-01', cliente: 'João da Silva'));
      await ds.addMesaComanda(_mesa('m2', 'MESA-02'));
      await ds.addMesaComanda(_comanda('c1', 'CMD-001', cliente: 'Maria Souza'));
    });
    return ds;
  }

  Future<void> _limpar(WidgetTester tester, DataService ds) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 16));
    ds.dispose();
    SyncMonitorService.instance.dispose();
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(minutes: 7));
      tester.takeException();
    }
  }

  testWidgets('CozinhaMesasFuncionarioPage renderiza mesas e comandas no desktop sem erro de layout',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ds = await _criarDataService(tester);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataService>.value(value: ds),
          ChangeNotifierProvider<AuthService>.value(value: AuthService()),
          ChangeNotifierProvider<ThemeService>.value(value: ThemeService()),
        ],
        child: const MaterialApp(home: CozinhaMesasFuncionarioPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('MESA-01'), findsOneWidget);
    expect(find.text('MESA-02'), findsOneWidget);
    expect(find.text('João da Silva'), findsOneWidget);

    // Simula hover do mouse sobre o quadro
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('MESA-01')));
    await tester.pumpAndSettle();

    // Troca para aba COMANDAS
    await tester.tap(find.text('COMANDAS'));
    await tester.pumpAndSettle();
    expect(find.text('CMD-001'), findsOneWidget);
    expect(find.text('Maria Souza'), findsOneWidget);

    // Abre a comanda
    await tester.tap(find.text('CMD-001'));
    await tester.pumpAndSettle();
    expect(find.text('Comanda CMD-001'), findsOneWidget);

    await _limpar(tester, ds);
  });

  testWidgets('CozinhaMesasFuncionarioPage renderiza mesas e comandas no celular sem overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ds = await _criarDataService(tester);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataService>.value(value: ds),
          ChangeNotifierProvider<AuthService>.value(value: AuthService()),
          ChangeNotifierProvider<ThemeService>.value(value: ThemeService()),
        ],
        child: const MaterialApp(home: CozinhaMesasFuncionarioPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('MESA-01'), findsOneWidget);
    expect(find.text('MESA-02'), findsOneWidget);

    await _limpar(tester, ds);
  });

  testWidgets('ControleMesasComandasPage renderiza mesas e comandas sem erro de layout',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ds = await _criarDataService(tester);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataService>.value(value: ds),
          ChangeNotifierProvider<AuthService>.value(value: AuthService()),
          ChangeNotifierProvider<ThemeService>.value(value: ThemeService()),
        ],
        child: const MaterialApp(home: ControleMesasComandasPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('MESA-01'), findsOneWidget);

    await _limpar(tester, ds);
  });
}
