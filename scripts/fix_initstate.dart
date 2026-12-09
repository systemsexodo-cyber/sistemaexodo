with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Fix the initState - remove await from nome controller init
old_init = '''    _host = TextEditingController(text: EnvConfig.dbHost);
    _nomePcCtrl = TextEditingController(text: await ConfigServidorMobile.carregarNomePc());'''

new_init = '''    _host = TextEditingController(text: EnvConfig.dbHost);
    _nomePcCtrl = TextEditingController();'''

if old_init in content:
    content = content.replace(old_init, new_init)
    print('OK: initState fixed')
else:
    print('NOT FOUND: old_init')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: initState fixed')
