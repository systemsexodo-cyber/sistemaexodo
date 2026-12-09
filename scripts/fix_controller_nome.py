import json

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Add controller declaration after _nuvemSenha
old_decl = '  late final TextEditingController _nuvemSenha;'
new_decl = '''  late final TextEditingController _nuvemSenha;
  late final TextEditingController _nomePc;'''

if old_decl in content:
    content = content.replace(old_decl, new_decl)
    print('OK: controller decl added')
else:
    print('NOT FOUND: old_decl')

# Initialize _nomePc controller in initState - after _host initialization
old_init_host = '''_host = TextEditingController(text: EnvConfig.dbHost);'''

new_init_host = '''_host = TextEditingController(text: EnvConfig.dbHost);
    _nomePc = TextEditingController(text: await ConfigServidorMobile.carregarNomePc());'''

if old_init_host in content:
    content = content.replace(old_init_host, new_init_host)
    print('OK: initState updated with _nomePc')
else:
    print('NOT FOUND: old_init_host - checking alternate')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: controller fix applied')
