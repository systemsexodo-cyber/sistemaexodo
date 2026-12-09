with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# The issue is the '...[' syntax - replace with proper conditional
old_lan_indicator = '''    // Mostrar indicador de quando LAN cai\r\n    if (_modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando) ...[\r\n      Row(\r\n        children: [\r\n          Icon(\r\n            Icons.wifi_off,\r\n            color: Colors.orange,\r\n            size: 16,\r\n          ),\r\n          const SizedBox(width: 4),\r\n          Text(\r\n            'LAN sem resposta - usando nuvem',\r\n            style: TextStyle(color: Colors.orange, fontSize: 11),\r\n          ),\r\n        ],\r\n      ),\r\n      const SizedBox(height: 6),\r\n    ]'''

new_lan_indicator = '''    // Mostrar indicador de quando LAN cai\n    if (_modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando) ...?[
      Row(\n        children: [\n          Icon(\n            Icons.wifi_off,\n            color: Colors.orange,\n            size: 16,\n          ),\n          const SizedBox(width: 4),\n          Text(\n            'LAN sem resposta - usando nuvem',\n            style: TextStyle(color: Colors.orange, fontSize: 11),\n          ),\n        ],\n      ),\n      const SizedBox(height: 6),\n    ]?const SizedBox.shrink()'''

# Actually, the proper Dart syntax for conditional widget insertion in a column is using ?...
# Let me use a different approach - wrap in a Container with condition

# Actually, let me just replace the whole block with a simpler approach
# Using if-else within the widget tree

old_block_start = '''    // Mostrar indicador de quando LAN cai\r\n    if (_modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando) ...?['''

new_block_start = '''    // Indicador LAN - será inserido no corpo do Column abaixo'''

if old_block_start in content:
    content = content.replace(old_block_start, new_block_start)
    print('OK: replaced block start')
else:
    print('NOT FOUND: old_block_start')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: syntax fixed')
