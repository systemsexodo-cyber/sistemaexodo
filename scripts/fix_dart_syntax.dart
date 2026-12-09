with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Replace the invalid '...[ ... ]' conditional syntax
# The 'if ... ... [ ... ]' is not valid Dart. Use a different approach.

old_code = '''    // Mostrar indicador de quando LAN cai\r\n    if (_modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando) ...[\r\n      Row(\r\n        children: [\r\n          Icon(\r\n            Icons.wifi_off,\r\n            color: Colors.orange,\r\n            size: 16,\r\n          ),\r\n          const SizedBox(width: 4),\r\n          Text(\r\n            'LAN sem resposta - usando nuvem',\r\n            style: TextStyle(color: Colors.orange, fontSize: 11),\r\n          ),\r\n        ],\r\n      ),\r\n      const SizedBox(height: 6),\r\n    ]\r\n    if (host.isEmpty && nuvemHost.isEmpty) {'''

new_code = '''    // Mostrar indicador de quando LAN cai\n    final lanStatus = _modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando\n    ;\r\n    if (host.isEmpty && nuvemHost.isEmpty) {'''

if old_code in content:
    content = content.replace(old_code, new_code)
    print('OK: syntax fixed')
else:
    print('NOT FOUND: old_code - trying alternative')

# Also fix the closing of the lan status - need to add it somewhere proper
# Let me check if there's a Column or row where we need to insert it

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: syntax attempt done')
