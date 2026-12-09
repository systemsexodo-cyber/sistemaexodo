with open('lib/services/config_servidor_mobile.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Add name key and functions before the final closing brace
old_end = '''  static Future<void> salvarUltimoDestino(String host, int porta) async {
    if (!aplicavel) return;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_chaveUltimoHost, host);
      await sp.setString(_chaveUltimoPorta, '$porta');
    } catch (_) {}
  }
}\n'''

new_end = '''  /// Nome do computador salvo no aparelho.\n  /// Usado para identificar o PC na rede local sem precisar do IP.\n  static const String _chaveNomePc = 'exodo_nome_pc';\n\n  /// Lê o nome do computador salvo.\n  static Future<String> carregarNomePc() async {
    if (!aplicavel) return '';
    try {
      final sp = await SharedPreferences.getInstance();
      return (sp.getString(_chaveNomePc) ?? '').trim();
    } catch (e) {
      debugPrint('>>> [ConfigServidor] Erro ao ler nome do PC: $e');
      return '';
    }
  }\n\n  /// Grava o nome do computador escolhido na tela \"Configurar servidor\".\n  static Future<void> salvarNome(String nome) async {
    if (!aplicavel) return;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_chaveNomePc, nome.trim());
    } catch (e) {
      debugPrint('>>> [ConfigServidor] Erro ao salvar nome do PC: $e');
    }
  }
}\n'''

if old_end in content:
    content = content.replace(old_end, new_end)
    print('OK: nome functions added to mobile')
else:
    print('NOT FOUND: old_end')

# Write back
with open('lib/services/config_servidor_mobile.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: mobile file updated')
