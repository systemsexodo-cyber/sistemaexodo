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

# 4. Add nome campo widget after IP campo
old_after_ip = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 14),'''

new_after_ip = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 6),\n              _campo(\n                controller: _nomePcCtrl,\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 14),'''

if old_after_ip in content:
    content = content.replace(old_after_ip, new_after_ip)
    print('OK: nome widget added')
else:
    print('NOT FOUND: old_after_ip')

# 4b. Show name in UI after status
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
    print('NOT FOUND: old_status_block')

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
