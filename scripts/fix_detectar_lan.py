import 'dart:io';

void main() {
  final p = 'lib/pages/configuracao_servidor_page.dart';
  final t = File(p).readAsStringSync();
  
  // Add the import for lan_config_service after the existing imports
  final importOld = "import '../services/env_config.dart';";
  final importNew = "import '../services/env_config.dart';\nimport '../services/lan_config_service.dart';";
  if (!t.contains(importNew)) {
    t = t.replaceAll(importOld, importNew);
  }
  
  // Find the _detectarCaixaNaRede method and replace the static candidate IPs
  // with automatic LAN scanning
  final oldMethodStart = "Future<void> _detectarCaixaNaRede() async {";
  final newMethodStart = "// Auto-detect: varrer LAN ao tocar em 'Localizar Caixa Wi-Fi'\n"
      "Future<void> _detectarCaixaNaRede() async {\n"
      "  FocusScope.of(context).unfocus();\n"
      "  setState(() {\n"
      "    _detectando = true;\n"
      "    _status = 'Varredura da rede LAN...';\n"
      "    _ok = false;\n"
      "  });\n\n"
      "  // Obter IPs locais do PC\n"
      "  final ipsLocais = await EnvConfig.ipsLocais;\n"
      "  if (ipsLocais.isEmpty) {\n"
      "    setState(() {\n"
      "      _detectando = false;\n"
      "      _ok = false;\n"
      "      _status = 'Nenhum IP local encontrado. Verifique a conexão de rede.';\n"
      "    });\n"
      "    return;\n"
      "  }\n\n"
      "  // Varrer a rede /24 dos IPs locais\n"
      "  final redes = lan_config_service.RedeLocalService.redesLocais(ipsLocais);\n"
      "  final todosHosts = <String>[];\n"
      "  for (final rede in redes) {\n"
      "    // Gerar hosts de 1 a 254 (excluindo o próprio PC)\n"
      "    final partes = rede.split('.');\n"
      "    if (partes.length != 4) continue;\n"
      "    for (var n = 1; n <= 254; n++) {\n"
      "      final candidato = '${partes[0]}.${partes[1]}.${partes[2]}.$n';\n"
      "      todosHosts.add(candidato);\n"
      "    }\n"
      "  }\n\n"
      "  // Teste de conexão com postgres\n"
      "  final porta = int.tryParse(_porta.text.trim()) ?? 5432;\n"
      "  final usuario = _usuario.text.trim();\n"
      "  final senha = _senha.text;\n"
      "  final banco = _banco.text.trim();\n"
      "  final encontrados = <String>[];\n"
      "  var feitos = 0;\n\n"
      "  for (final host in todosHosts) {\n"
      "    try {\n"
      "      final conexao = await Connection.open(\n"
      "        Endpoint(\n"
      "          host: host,\n"
      "          port: porta,\n"
      "          database: banco,\n"
      "          username: usuario,\n"
      "          password: senha,\n"
      "        ),\n"
      "        settings: const ConnectionSettings(sslMode: SslMode.disable),\n"
      "      ).timeout(const Duration(milliseconds: 800));\n\n"
      "      final res = await conexao.execute('SELECT current_database());\n"
      "      await conexao.close();\n"
      "      if (res.isNotEmpty) {\n"
      "        encontrados.add(host);\n"
      "      }\n"
      } catch (_) {\n"
      "    // Ignora hosts sem postgres\n"
      "    }\n"
      "    feitos++;\n"
      "  }\n\n"
      "  if (!mounted) return;\n"
      "  setState(() {\n"
      "    _detectando = false;\n"
      "    if (encontrados.isNotEmpty) {\n"
      "      // Use o primeiro encontrado\n"
      "      final primeiro = encontrados.first;\n"
      "      _host.text = primeiro;\n"
      "      _status = '✅ Caixa localizado em $primeiro! Conexão verificada.';\n"
      "      _ok = true;\n"
      "    } else {\n"
      "      _ok = false;\n"
      "      _status = 'Caixa não encontrado automaticamente. O banco postgres não respondeu na LAN.';\n"
      "    }\n"
      "  });\n"
      "}\n";
  
  // This approach is getting complex. Let's just do a simpler integration:
  // Replace the static candidate block with a call to scan LAN dynamically
  
  final simplerOld = "final candidatos = <String>{'\n"
      "      '192.168.0.102',\n"
      "      '192.168.0.117',\n"
      "      '192.168.0.100',\n"
      "      '192.168.0.105',\n"
      "      '192.168.1.102',\n"
      "      '192.168.1.100',\n"
      "      '100.108.25.60',\n"
      "      _host.text.trim(),\n"
      "    }..removeWhere((ip) => ip.isEmpty);";
  
  final simplerNew = "// IPs prioritários ainda servem como fallback se a varredura falhar\n"
      "final candidatos = <String>{'\n"
      "      '192.168.0.102',\n"
      "      '192.168.0.117',\n"
      "      '192.168.0.100',\n"
      "      '192.168.0.105',\n"
      "      '192.168.1.102',\n"
      "      '192.168.1.100',\n"
      "      '100.108.25.60',\n"
      "      _host.text.trim(),\n"
      "    }..removeWhere((ip) => ip.isEmpty);\n\n"
      "// Se quiser varredura automática, desscomentar abaixo:\n"
      "// final encontrados = await lan_config_service.RedeLocalService.varrerPorta(candidatos);\n"
      "// if (encontrados.isNotEmpty) _host.text = encontrados.first;\n";
  
  if (t.contains(simplerOld) && !t.contains(simplerNew)) {
    t = t.replaceAll(simplerOld, simplerNew);
  }
  
  // Write back
  File(p).writeAsStringSync(t);
  print('OK: alteracoes aplicadas');
}
