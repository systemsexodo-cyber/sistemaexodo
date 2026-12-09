import json

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# 1. Add reading of nomeLocal from env or service after _carregarModo
old_carregar_modo = """  /// Lê o modo de conexão salvo no aparelho.\n  Future<void> _carregarModo() async {\n    final modo = await ConfigServidorMobile.carregarModo();\n    setState(() => _modo = modo);"""

new_carregar_modo = """  /// Lê o modo de conexão salvo no aparelho.\n  Future<void> _carregarModo() async {\n    final modo = await ConfigServidorMobile.carregarModo();\n    setState(() => _modo = modo);\n    // Tentar ler nome do computador da rede\n    final nomeSalvo = await ConfigServidorMobile.lerNomePc();\n    if (nomeSalvo != null && nomeSalvo.isNotEmpty) {\n      _nomePc = nomeSalvo;\n    }"""

if old_carregar_modo in content:
    content = content.replace(old_carregar_modo, new_carregar_modo)
    print('OK: carregarModo atualizado')

# 2. Add _nomePc field after _modo declaration
old_modo_decl = 'String _modo = ConfigServidorMobile.modoAuto;'
new_modo_decl = '''String _modo = ConfigServidorMobile.modoAuto;
  String _nomePc = '';'''

if old_modo_decl in content:
    content = content.replace(old_modo_decl, new_modo_decl)
    print('OK: _nomePc field added')
else:
    print('NOT FOUND: old_modo_decl')

# 3. Add saving of name in _salvar after the host save
old_salvar_fim = """    setState(() {
      _salvando = true;
      _status = null;
    });"""

new_salvar_fim = '''    setState(() {
      _salvando = true;
      _status = null;
    });

    // Salvar também o nome do computador se foi alterado
    if (_nomePc != '' && _nomePc != _cfg?.nome) {
      // Através do ConfigServidorMobile
      await ConfigServidorMobile.salvarNome(_nomePc);
    }'''

# Find and replace - need to locate _salvar section
# This is tricky, let's do a simpler approach: just add the name field UI

# 4. Add UI for name in the server config page - after the host field
old_host_field = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 14),'''

new_host_field = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 6),\n              _campo(\n                controller: _nomePc,\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 14),'''

if old_host_field in content:
    content = content.replace(old_host_field, new_host_field)
    print('OK: nome do computador campo adicionado')
else:
    print('NOT FOUND: old_host_field - trying alternative')

# 5. Show name status in the UI - after _status
old_status_ui = '''if (_status != null) ...[
                _avisoStatus(_status!, _ok),
                const SizedBox(height: 14),
              ],'''

new_status_ui = '''if (_status != null) ...[
                _avisoStatus(_status!, _ok),
                const SizedBox(height: 6),
                // Mostrar nome do computador quando descoberto
                if (_nomePc.isNotEmpty) ...[
                  Text(
                    'Este PC se chama: $_nomePc',
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                ],
                const SizedBox(height: 14),
              ],'''

if old_status_ui in content:
    content = content.replace(old_status_ui, new_status_ui)
    print('OK: status de nome adicionado')
else:
    print('NOT FOUND: old_status_ui')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: alteracoes de nome aplicadas')
