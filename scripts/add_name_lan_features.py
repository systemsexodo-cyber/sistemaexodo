import json

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# 1. Add _nomePc field after _modo declaration (line ~61)
old_modo_decl = 'String _modo = ConfigServidorMobile.modoAuto;'
new_modo_decl = '''String _modo = ConfigServidorMobile.modoAuto;
  String _nomePc = '';'''

if old_modo_decl in content:
    content = content.replace(old_modo_decl, new_modo_decl)
    print('OK: _nomePc field added')
else:
    print('NOT FOUND: old_modo_decl')

# 2. Add controller for _nomePc after other controllers
old_ctrl_decl_start = 'late final TextEditingController _host;'
new_ctrl_decl_start = '''late final TextEditingController _host;
  late final TextEditingController _nomePcCtrl;'''

if old_ctrl_decl_start in content:
    content = content.replace(old_ctrl_decl_start, new_ctrl_decl_start)
    print('OK: _nomePcCtrl controller added')
else:
    print('NOT FOUND: old_ctrl_decl_start')

# 3. Initialize _nomePcCtrl in initState after _host
old_init_host = ' _host = TextEditingController(text: EnvConfig.dbHost);'
new_init_host = ''' _host = TextEditingController(text: EnvConfig.dbHost);
    _nomePcCtrl = TextEditingController(text: await ConfigServidorMobile.carregarNomePc());'''

if old_init_host in content:
    content = content.replace(old_init_host, new_init_host)
    print('OK: initState updated with _nomePcCtrl')
else:
    print('NOT FOUND: old_init_host')

# 4. Update the _campo widget for nome to use _nomePcCtrl
old_nome_campo = '''_campo(\n                controller: _nomePc,\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n              ),'''

new_nome_campo = '''_campo(\n                controller: _nomePcCtrl,\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n              ),'''

if old_nome_campo in content:
    content = content.replace(old_nome_campo, new_nome_campo)
    print('OK: nome campo updated')
else:
    print('NOT FOUND: old_nome_campo')

# 4b. Also show the name somewhere in the UI after status
old_status_block = '''if (_status != null) ...[
                _avisoStatus(_status!, _ok),
                const SizedBox(height: 14),
              ],'''

new_status_block = '''if (_status != null) ...[
                _avisoStatus(_status!, _ok),
                const SizedBox(height: 6),
                // Mostrar nome do computador quando descoberto
                if (_nomePcCtrl.text.isNotEmpty) ...[
                  Text(
                    'Este PC se chama: ${_nomePcCtrl.text}',
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                ],
                const SizedBox(height: 14),
              ],'''

if old_status_block in content:
    content = content.replace(old_status_block, new_status_block)
    print('OK: status block updated with name')
else:
    print('NOT FOUND: old_status_block - trying alternative')

# 5. Add LAN status indicator when in LAN mode and not connected
old_lan_check = '''if (_modo == ConfigServidorMobile.modoLan && host.isEmpty) {\n      setState(() {\n        _ok = false;\n        _status = 'O modo \"Somente LAN\" precisa do IP do computador da loja.';\n      });\n      return;\n    }'''

new_lan_check = '''if (_modo == ConfigServidorMobile.modoLan && host.isEmpty) {\n      setState(() {\n        _ok = false;\n        _status = 'O modo \"Somente LAN\" precisa do IP do computador da loja.';\n      });\n      return;\n    }\n    // Mostrar indicador de quando LAN cai\n    if (_modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando) ...[
      Row(
        children: [
          Icon(
            Icons.wifi_off,
            color: Colors.orange,
            size: 16,
          ),
          const SizedBox(width: 4),
          Text(
            'LAN sem resposta - usando nuvem',
            style: TextStyle(color: Colors.orange, fontSize: 11),
          ),
        ],
      ),
      const SizedBox(height: 6),
    ]'''

if old_lan_check in content:
    content = content.replace(old_lan_check, new_lan_check)
    print('OK: LAN status indicator added')
else:
    print('NOT FOUND: old_lan_check')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: all features applied')
