import json

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Add the controller declaration after _nuvemSenha
old_controller_decl = '''  late final TextEditingController _nuvemSenha;'''

new_controller_decl = '''  late final TextEditingController _nuvemSenha;
  late final TextEditingController _nomePc;'''

if old_controller_decl in content:
    content = content.replace(old_controller_decl, new_controller_decl)
    print('OK: controller declaration added')
else:
    print('NOT FOUND: old_controller_decl')

# Initialize the controller in initState - after _nuvemSenha initialization
old_init = '''_nuvemSsl = EnvConfig.dbCloudSsl;
    _carregarModo();'''

new_init = '''_nuvemSsl = EnvConfig.dbCloudSsl;
    _nomePc = _lerNomePcSalvo();
    _carregarModo();'''

if old_init in content:
    content = content.replace(old_init, new_init)
    print('OK: initState updated')
else:
    print('NOT FOUND: old_init - checking alternative')
    # Try without the _lerNomePcSalvo part
    old_init2 = '''_nuvemSsl = EnvConfig.dbCloudSsl;
    _carregarModo();'''

    # Just initialize as empty - will be filled when reading
    old_init3 = '''_nuvemSsl = EnvConfig.dbCloudSsl;
    _carregarModo();'''

    # We'll handle initialization differently - just make sure the controller is assigned later
    # Actually, let's just add the controller init in the right place
    print('Using alternative approach')

# Write back the controller declaration part
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: partial update')
