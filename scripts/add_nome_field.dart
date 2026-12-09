with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# 1. Add String _nomePc = '' after String _modo = ConfigServidorMobile.modoAuto;
old_decl = 'String _modo = ConfigServidorMobile.modoAuto;'
new_decl = '''String _modo = ConfigServidorMobile.modoAuto;
  String _nomePc = '';'''

if old_decl in content:
    content = content.replace(old_decl, new_decl)
    print('OK: _nomePc field added')
else:
    print('NOT FOUND: old_decl')

# 2. Add controller declaration after other controllers
old_ctrl = 'late final TextEditingController _host;'
new_ctrl = '''late final TextEditingController _host;
  late final TextEditingController _nomePcCtrl;'''

if old_ctrl in content:
    content = content.replace(old_ctrl, new_ctrl)
    print('OK: controller decl added')
else:
    print('NOT FOUND: old_ctrl')

# 3. Initialize _nomePcCtrl in initState
old_init = ' _host = TextEditingController(text: EnvConfig.dbHost);'
new_init = ''' _host = TextEditingController(text: EnvConfig.dbHost);
    _nomePcCtrl = TextEditingController(text: await ConfigServidorMobile.carregarNomePc());'''

if old_init in content:
    content = content.replace(old_init, new_init)
    print('OK: initState updated')
else:
    print('NOT FOUND: old_init')

# 4. Replace the nome campo widget - find the exact text
old_campo = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 6),'''

new_campo = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 6),\n              _campo(\n                controller: _nomePcCtrl,\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 6),'''

if old_campo in content:
    content = content.replace(old_campo, new_campo)
    print('OK: nome campo widget added')
else:
    print('NOT FOUND: old_campo - checking alternative')
    # Try without the exact whitespace match
    old_campo2 = '_campo(\n                controller: _host,\n'

    if old_campo2 in content:
        print('Found partial - the host campo is there')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: field addition complete')
