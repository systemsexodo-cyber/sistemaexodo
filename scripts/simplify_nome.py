import json

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Remove the controller declaration for _nomePc that was added incorrectly
old_ctrl_decl = '''  late final TextEditingController _nomePc;'''

new_ctrl_decl = '''  /// Nome do computador (lido do SharedPreferences ou definido manualmente).'''

if old_ctrl_decl in content:
    content = content.replace(old_ctrl_decl, new_ctrl_decl)
    print('OK: controller declaration simplified')
else:
    print('NOT FOUND: old_ctrl_decl')

# Remove the controller from the _campo widget
old_widget = '''_campo(\n                controller: _nomePc,\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n              ),'''

new_widget = '''_campo(\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n                initialValue: _nomePc,)\n              '''

if old_widget in content:
    content = content.replace(old_widget, new_widget)
    print('OK: widget simplified')
else:
    print('NOT FOUND: old_widget')

# Initialize _nomePc from saved name in initState - after _carregarModo
old_init = '''_nuvemSsl = EnvConfig.dbCloudSsl;
    _carregarModo();'''

new_init = '''_nuvemSsl = EnvConfig.dbCloudSsl;
    // Ler nome salvo do SharedPreferences
    _nomePc = await ConfigServidorMobile.carregarNomePc();'''

if old_init in content:
    content = content.replace(old_init, new_init)
    print('OK: initState updated with name load')
else:
    print('NOT FOUND: old_init')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: nome handling simplified')
